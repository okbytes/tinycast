import AppKit

struct AXGeometry {
    let anchorHeight: CGFloat

    func flip(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: anchorHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    func flip(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: anchorHeight - point.y)
    }
}

@MainActor
enum AXScreens {
    typealias Engine = WindowPlacementEngine
    typealias Window = Engine.DockRecovery.Window

    struct Display: Equatable {
        let name: String
        let screen: Engine.Screen
        let visible: CGRect

        var bottomInset: CGFloat { max(0, screen.frame.maxY - visible.maxY) }
    }

    struct Snapshot {
        let geometry: AXGeometry
        let displays: [Display]
        let screens: [Engine.Screen]
        let preferences: Engine.DockPreferences
        let bottomDockReservations: [Int: CGFloat]

        @MainActor
        init() {
            let raw = NSScreen.screens.map { ($0, $0.frame, $0.visibleFrame) }
            let primary = raw.first { $0.1.origin == .zero } ?? raw.first
            let geometry = AXGeometry(anchorHeight: primary?.1.height ?? 0)
            let preferences = AXScreens.dockPreferences()
            var reservations: [Int: CGFloat] = [:]
            let displays = raw.enumerated().map { index, item in
                let (screen, bounds, workArea) = item
                let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                let id = number?.intValue ?? -(index + 1)
                let frame = geometry.flip(bounds)
                let visible = geometry.flip(workArea)
                // Only the menu bar affects placement. The Dock constrains what an app accepts.
                let usable = CGRect(
                    x: frame.minX, y: visible.minY, width: frame.width, height: frame.maxY - visible.minY)
                let display = Display(
                    name: screen.localizedName, screen: Engine.Screen(id: id, frame: frame, usableFrame: usable),
                    visible: visible)
                if preferences.reservesBottom(display.bottomInset) { reservations[id] = display.bottomInset }
                return display
            }
            self.geometry = geometry
            self.displays = displays
            screens = displays.map(\.screen)
            self.preferences = preferences
            bottomDockReservations = reservations
        }
    }

    static func dockPreferences() -> Engine.DockPreferences {
        let raw = UserDefaults.standard.persistentDomain(forName: "com.apple.dock")
        return Engine.DockPreferences(
            autohide: raw?["autohide"] as? Bool, orientation: raw?["orientation"] as? String,
            tileSize: raw?["tilesize"] as? Int, magnification: raw?["magnification"] as? Bool)
    }

    struct DockWindow: Equatable {
        let pid: pid_t
        let nameOnly: Bool
        let frame: CGRect
        let layer: Int
        let alpha: CGFloat
    }

    struct WindowList {
        var visible: [CGWindowID: Window] = [:]
        var owners: [CGWindowID: String] = [:]
        var dock: [DockWindow] = []
    }

    static func windows(on screens: [Engine.Screen], diagnostics: Bool = false) -> WindowList? {
        guard let rows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
            as? [[String: Any]]
        else { return nil }
        let own = ProcessInfo.processInfo.processIdentifier
        let dockPIDs = diagnostics
            ? Set(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                .map(\.processIdentifier)) : []
        var result = WindowList()
        for row in rows {
            guard let layer = row[kCGWindowLayer as String] as? Int, layer >= 0,
                let pid = row[kCGWindowOwnerPID as String] as? Int32,
                let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds)
            else { continue }
            let alpha = (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let owner = row[kCGWindowOwnerName as String] as? String
            if diagnostics, dockPIDs.contains(pid) || (dockPIDs.isEmpty && owner == "Dock") {
                result.dock.append(DockWindow(
                    pid: pid, nameOnly: dockPIDs.isEmpty, frame: frame, layer: layer, alpha: alpha))
            }
            guard layer == 0, alpha > 0, frame.width > 50, frame.height > 50, pid != own,
                let id = row[kCGWindowNumber as String] as? CGWindowID, id != 0,
                let host = Engine.screen(containing: frame, in: screens), host.frame.intersects(frame)
            else { continue }
            result.visible[id] = Window(pid: pid, displayID: host.id, frame: frame)
            if diagnostics { result.owners[id] = owner }
        }
        return result
    }

    enum Event {
        case start, poll, notified, space, wake, activated(pid_t)
    }

    struct Sample: NotificationCenter.MainActorMessage {
        typealias Subject = Sampler
        let event: Event
        let snapshot: Snapshot
        let windows: WindowList?
        let mouse: CGPoint
        let buttons: Int
        let time: ContinuousClock.Instant

        @MainActor
        init(_ event: Event, snapshot: Snapshot, diagnostics: Bool = false) {
            self.event = event
            self.snapshot = snapshot
            time = .now
            windows = AXScreens.windows(on: snapshot.screens, diagnostics: diagnostics)
            mouse = snapshot.geometry.flip(NSEvent.mouseLocation)
            buttons = NSEvent.pressedMouseButtons
        }
    }

    /// One read-only source feeds independent diagnostic and recovery subscribers.
    @MainActor
    final class Sampler {
        private var tokens: [NotificationToken] = []
        private var poll: Task<Void, Never>?

        func start() {
            guard poll == nil else { return }
            let workspace = NSWorkspace.shared.notificationCenter
            let events: [(NotificationCenter, Notification.Name, Event)] = [
                (.default, NSApplication.didChangeScreenParametersNotification, .notified),
                (workspace, NSWorkspace.activeSpaceDidChangeNotification, .space),
                (workspace, NSWorkspace.screensDidWakeNotification, .wake),
                (workspace, NSWorkspace.didWakeNotification, .wake),
            ]
            for (center, name, event) in events {
                let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.publish(event) }
                }
                tokens.append(NotificationToken(token, center: center))
            }
            for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didUnhideApplicationNotification] {
                let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    else { return }
                    let pid = app.processIdentifier
                    Task { @MainActor [weak self] in self?.publish(.activated(pid)) }
                }
                tokens.append(NotificationToken(token, center: workspace))
            }
            poll = Task { [weak self] in
                self?.publish(.start)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2), tolerance: .milliseconds(250))
                    guard let self, !Task.isCancelled else { return }
                    publish(.poll)
                }
            }
        }

        private func publish(_ event: Event) {
            let sample = Sample(event, snapshot: Snapshot(), diagnostics: true)
            NotificationCenter.default.post(sample, subject: self)
        }

        deinit {
            poll?.cancel()
        }
    }
}
