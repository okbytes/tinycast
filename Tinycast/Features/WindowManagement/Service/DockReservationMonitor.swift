import AppKit
import os

@MainActor
final class DockReservationMonitor {
    private nonisolated static let logger = Logger(subsystem: "com.tinycast.app", category: "dock-watch")

    // Public so an exported log can distinguish windows without titles or content.
    private nonisolated static func log(_ line: String) {
        logger.notice("\(line, privacy: .public)")
    }

    private let sampler = AXScreens.Sampler()
    private var subscription: NotificationCenter.ObservationToken?
    private var tokens: [NotificationToken] = []
    private var lastScreens: [AXScreens.Display] = []
    private var lastPreferences: WindowPlacementEngine.DockPreferences?
    private var windows: AXScreens.WindowList?
    private var episodes: [Int: ContinuousClock.Instant] = [:]

    func start() {
        guard subscription == nil else { return }
        subscription = NotificationCenter.default.addObserver(of: sampler, for: AXScreens.Sample.self) { [weak self] sample in
            self?.record(sample)
        }
        sampler.start()
        let workspace = NSWorkspace.shared.notificationCenter
        let appEvents: [(Notification.Name, String)] = [
            (NSWorkspace.didActivateApplicationNotification, "activated"),
            (NSWorkspace.didLaunchApplicationNotification, "launched"),
            (NSWorkspace.didTerminateApplicationNotification, "quit"),
        ]
        for (name, verb) in appEvents {
            tokens.append(
                NotificationToken(
                    workspace.addObserver(forName: name, object: nil, queue: .main) { note in
                        let app =
                            note.userInfo?[NSWorkspace.applicationUserInfoKey]
                            as? NSRunningApplication
                        Self.log("\(verb) \(app?.localizedName ?? "?")")
                    }, center: workspace))
        }
        let plainEvents: [(Notification.Name, String)] = [
            (NSWorkspace.activeSpaceDidChangeNotification, "space changed"),
            (NSWorkspace.screensDidSleepNotification, "screens slept"),
            (NSWorkspace.screensDidWakeNotification, "screens woke"),
            (NSWorkspace.didWakeNotification, "system woke"),
            (NSWorkspace.sessionDidResignActiveNotification, "session resigned"),
            (NSWorkspace.sessionDidBecomeActiveNotification, "session active"),
        ]
        for (name, label) in plainEvents {
            tokens.append(
                NotificationToken(
                    workspace.addObserver(forName: name, object: nil, queue: .main) { _ in
                        Self.log(label)
                    }, center: workspace))
        }
    }

    deinit {
        if let subscription { NotificationCenter.default.removeObserver(subscription) }
    }

    private func record(_ sample: AXScreens.Sample) {
        let snapshot = sample.snapshot
        let reason: String?
        switch sample.event {
        case .start: reason = "start"
        case .notified: reason = "screens notified"
        default:
            let changed = snapshot.displays != lastScreens || snapshot.preferences != lastPreferences
            reason = changed ? "screens changed silently" : nil
        }
        let mouse = "mouse AX pt \(Int(sample.mouse.x)),\(Int(sample.mouse.y)) buttons \(sample.buttons)"
        if let reason {
            let screens = Self.describeScreens(snapshot)
            let preferences = Self.describePreferences(snapshot.preferences)
            Self.log("\(reason) \(screens); \(preferences); dock \(Self.describeDock(sample)); \(mouse)")
        } else if sample.windows?.dock != windows?.dock {
            Self.log("dock \(Self.describeDock(sample)); \(mouse)")
        }
        lastScreens = snapshot.displays
        lastPreferences = snapshot.preferences
        noteEpisodes(sample)
        if let current = sample.windows, let windows {
            for (id, window) in current.visible {
                guard let old = windows.visible[id], old.pid == window.pid,
                    Self.keepsTopLeftAndWidth(old.frame, window.frame)
                else { continue }
                let lift = Int(old.frame.maxY - window.frame.maxY)
                let edge = "bottom \(Int(old.frame.maxY)) → \(Int(window.frame.maxY))"
                let owner = current.owners[id] ?? "pid \(window.pid)"
                if lift > Int(AXWindowAccess.clampTolerance) {
                    Self.log("shrink \(owner) #\(id): \(edge), \(lift) pt; \(mouse)")
                } else if lift < -Int(AXWindowAccess.clampTolerance), sample.buttons == 0 {
                    Self.log("grow \(owner) #\(id): \(edge)")
                }
            }
        }
        windows = sample.windows
    }

    private func noteEpisodes(_ sample: AXScreens.Sample) {
        let reservations = sample.snapshot.bottomDockReservations
        for (id, began) in episodes where reservations[id] == nil {
            let seconds = (sample.time - began).components.seconds
            Self.log("episode ended on #\(id) after \(seconds) s")
            episodes[id] = nil
        }
        for (id, inset) in reservations where episodes[id] == nil {
            episodes[id] = sample.time
            Self.log("episode began on #\(id): \(inset) pt reserved")
        }
    }

    static func describePreferences(_ preferences: WindowPlacementEngine.DockPreferences) -> String {
        [
            "autohide \(preferences.autohide.map(String.init) ?? "unknown")",
            "orientation \(preferences.orientation ?? "unknown")",
            "tilesize \(preferences.tileSize.map(String.init) ?? "unknown")",
            "magnification \(preferences.magnification.map(String.init) ?? "unknown")",
        ].joined(separator: ", ")
    }

    static func describeScreens(_ snapshot: AXScreens.Snapshot) -> String {
        snapshot.displays.map { display in
            let frame = display.screen.frame
            let visible = display.visible
            let insets =
                "menu \(visible.minY - frame.minY) bottom \(display.bottomInset)"
                + " left \(visible.minX - frame.minX) right \(frame.maxX - visible.maxX)"
            let label = "\(display.name) #\(display.screen.id) AX pt"
            return "\(label) \(rect(frame)) visible \(rect(visible)) (\(insets))"
        }.joined(separator: "; ")
    }

    static func describeDock(_ sample: AXScreens.Sample) -> String {
        guard let dock = sample.windows?.dock else { return "window list unavailable" }
        guard !dock.isEmpty else { return "no windows" }
        return dock.map { window in
            let origin = window.nameOnly ? "owner name only" : "bundle"
            let surfaces = sample.snapshot.screens.compactMap { screen -> String? in
                guard screen.frame.intersects(window.frame) else { return nil }
                let kind = WindowPlacementEngine.dockSurface(window.frame, layer: window.layer, on: screen.frame)
                return "#\(screen.id) \(window.alpha > 0 ? kind.rawValue : "transparent")"
            }.joined(separator: ", ")
            return "pid \(window.pid) (\(origin)) layer \(window.layer) \(rect(window.frame)) \(surfaces)"
        }.joined(separator: ", ")
    }

    private static func keepsTopLeftAndWidth(_ old: CGRect, _ new: CGRect) -> Bool {
        abs(old.minX - new.minX) <= 1 && abs(old.minY - new.minY) <= 1
            && abs(old.width - new.width) <= 1
    }

    private static func rect(_ rect: CGRect) -> String {
        "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))×\(Int(rect.height))"
    }
}
