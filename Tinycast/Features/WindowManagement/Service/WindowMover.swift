import AppKit
import os
@preconcurrency import ApplicationServices

/// Applies window commands over AX. See docs/features/window-management.md#applying-a-placement.
@MainActor
final class WindowMover {
    /// `CFEqual`/`CFHash` are the supported identity; the pid separates two processes' elements.
    private struct ExternalKey: Hashable {
        let pid: pid_t
        let element: AXUIElement

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.pid == rhs.pid && CFEqual(lhs.element, rhs.element)
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(pid)
            hasher.combine(CFHash(element))
        }
    }

    /// A closed window's identifier can be reused; `decide` rejects the stale record on its frame.
    private enum WindowKey: Hashable {
        case external(ExternalKey)
        case own(ObjectIdentifier)
    }

    /// One of ours or another app's: an AX call into our own process would stall the main thread.
    @MainActor
    private enum Surface {
        case external(application: AXUIElement, window: AXUIElement)
        case own(NSWindow)

        var isFullScreen: Bool {
            switch self {
            case .external(_, let window): AXWindowAccess.isFullScreen(window)
            case .own(let window): window.styleMask.contains(.fullScreen)
            }
        }

        var canMove: Bool {
            switch self {
            case .external(_, let window):
                AXWindowAccess.isSettable(kAXPositionAttribute, on: window)
            case .own(let window): window.isMovable
            }
        }

        var canResize: Bool {
            switch self {
            case .external(_, let window):
                AXWindowAccess.isSettable(kAXSizeAttribute, on: window)
            case .own(let window): window.styleMask.contains(.resizable)
            }
        }

        func frame(in geometry: AXGeometry) -> CGRect? {
            switch self {
            case .external(_, let window): AXWindowAccess.frame(of: window)
            case .own(let window): geometry.flip(window.frame)
            }
        }

        func write(
            _ placement: WindowPlacementEngine.Placement, current: CGRect, canResize: Bool,
            canvas: CGRect?, geometry: AXGeometry, dockLines: () -> [WindowPlacementEngine.DockLine]
        ) -> CGRect? {
            let target =
                canResize
                ? placement.frame
                : WindowPlacementEngine.correctedFrame(
                    for: current, target: placement.frame, anchor: placement.anchor, canvas: canvas,
                    dockFit: false)
            // Exact: a tile that is one point out leaves a seam beside its neighbour.
            if current == target { return current }
            switch self {
            case .external(let application, let window):
                let restore = canResize ? AXWindowAccess.suppressEnhancedUserInterface(on: application) : {}
                defer { restore() }
                // The write plan lets a drift this small stand, so it is moved here.
                if current.size == target.size, !WindowPlacementEngine.originDrifted(current, from: target) {
                    guard AXWindowAccess.setPosition(target.origin, on: window) else { return nil }
                    return AXWindowAccess.frame(of: window)
                }
                return AXWindowAccess.write(
                    placement.frame, anchor: placement.anchor, to: window, current: current,
                    canResize: canResize, canvas: canvas, dockLines: dockLines)
            case .own(let window):
                return Self.writeOwn(
                    target, anchor: placement.anchor, to: window, canResize: canResize,
                    canvas: canvas, geometry: geometry, dockLines: dockLines)
            }
        }

        /// `setFrame` is atomic and local, so AX's size → position → size sequence buys nothing.
        private static func writeOwn(
            _ target: CGRect, anchor: WindowPlacementEngine.Anchor, to window: NSWindow,
            canResize: Bool, canvas: CGRect?, geometry: AXGeometry, dockLines: () -> [WindowPlacementEngine.DockLine]
        ) -> CGRect? {
            window.setFrame(geometry.flip(WindowPlacementEngine.rounded(target)), display: true)
            let actual = geometry.flip(window.frame)
            guard canResize, !actual.approximatelyEquals(target, tolerance: AXWindowAccess.clampTolerance)
            else { return actual }
            let dockFit = WindowPlacementEngine.clampedHoldFrame(
                asked: target, applied: actual, anchor: anchor, canResize: true,
                lines: dockLines(), tolerance: AXWindowAccess.clampTolerance) != nil
            let slot = WindowPlacementEngine.correctedFrame(
                for: actual, target: target, anchor: anchor, canvas: canvas, dockFit: dockFit)
            guard WindowPlacementEngine.originDrifted(actual, from: slot) else { return actual }
            window.setFrameOrigin(geometry.flip(slot).origin)
            return geometry.flip(window.frame)
        }
    }

    private static let logger = Logger(subsystem: "com.tinycast.app", category: "window-management")
    private var memory = WindowActionMemory<WindowKey>()
    private let dockShrinkGuard: DockShrinkGuard
    private var terminationToken: NotificationToken?
    private var windowCloseToken: NotificationToken?

    init(sampler: AXScreens.Sampler) {
        dockShrinkGuard = DockShrinkGuard(sampler: sampler)
        // Drop a quit app's windows rather than waiting for LRU eviction to reclaim them.
        let token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication
            else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated {
                self?.memory.forget { key in
                    guard case .external(let external) = key else { return false }
                    return external.pid == pid
                }
                self?.dockShrinkGuard.release(pid: pid)
            }
        }
        terminationToken = NotificationToken(token, center: NSWorkspace.shared.notificationCenter)

        // A closed window's identifier can be reused, so drop its record while it is still ours.
        let closeToken = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let closed = note.object as? NSWindow else { return }
            let key = WindowKey.own(ObjectIdentifier(closed))
            Task { @MainActor [weak self] in self?.memory.forget(key: key) }
        }
        windowCloseToken = NotificationToken(closeToken, center: .default)
    }

    /// The window a command targets, resolved once per press.
    private struct FocusedWindow {
        let surface: Surface
        let key: WindowKey
    }

    /// Runs `command` against `target`'s focused window, returning whether anything changed.
    @discardableResult
    func perform(
        _ command: WindowCommand.ID, target: WindowTarget?,
        preferences: WindowPlacementEngine.Preferences
    ) -> Bool {
        guard let focused = focusedWindow(of: target) else { return false }
        return place(focused, command: command, preferences: preferences)
    }

    func setEnabled(_ enabled: Bool) {
        dockShrinkGuard.setEnabled(enabled)
    }

    private func focusedWindow(of target: WindowTarget?) -> FocusedWindow? {
        switch target {
        case .own(let window):
            // No Accessibility grant is involved in placing one of our own windows.
            guard window.isVisible else { return nil }
            return FocusedWindow(surface: .own(window), key: .own(ObjectIdentifier(window)))
        case .external(let app):
            // Invoked from an explicit user gesture, so prompting for the grant is right here.
            guard !app.isTerminated,
                app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                Permissions.canControl(app, prompt: true)
            else { return nil }

            let application: AXUIElement
            let window: AXUIElement
            do {
                application = try AXWindowAccess.application(for: app.processIdentifier)
                guard let target = try AXWindowAccess.targetWindow(in: application) else { return nil }
                window = target
            } catch {
                let detail = "pid \(app.processIdentifier) \(error.attribute) AX \(error.status.rawValue)"
                Self.logger.notice("Window command failed to read \(detail, privacy: .public)")
                return nil
            }
            return FocusedWindow(
                surface: .external(application: application, window: window),
                key: .external(ExternalKey(pid: app.processIdentifier, element: window)))
        case nil:
            return nil
        }
    }

    /// The one decide → resolve → write → commit sequence every geometry press runs through.
    private func place(
        _ focused: FocusedWindow, command: WindowCommand.ID,
        preferences: WindowPlacementEngine.Preferences
    ) -> Bool {
        let surface = focused.surface
        let snapshot = AXScreens.Snapshot()
        // Tiling a natively fullscreen window fights the window server; leave it alone.
        guard !surface.isFullScreen, let current = surface.frame(in: snapshot.geometry) else { return false }

        let screens = snapshot.screens
        guard let host = WindowPlacementEngine.screen(containing: current, in: screens) else {
            return false
        }

        // One timestamp for the whole command, so the cycle timeout can't straddle two readings.
        let now = Date()
        let cycleLength = WindowCommandCatalog.cycleLength(for: command)
        let continued = memory.decide(
            key: focused.key, command: command, currentFrame: current, currentScreenID: host.id,
            cycleLength: cycleLength, now: now)
        let first = WindowPlacementEngine.firstStep(for: command, preferences: preferences)
        var input = WindowPlacementEngine.Input(
            command: command, windowFrame: current, screens: screens, step: continued ?? first,
            centerWidth: preferences.centerWidth)
        guard var placement = WindowPlacementEngine.placement(for: input) else { return false }

        // Checked before any write, so an unpositionable window is left untouched.
        guard surface.canMove else { return false }
        let canResize = placement.resizes && surface.canResize

        let canvas = WindowPlacementEngine.canvas(host.usableFrame)
        var latest = snapshot
        var lines: [WindowPlacementEngine.DockLine] = []
        var windowID: CGWindowID?
        if case .external(let key) = focused.key {
            lines = dockShrinkGuard.discover(snapshot, on: host.id)
            windowID = dockShrinkGuard.prepare(
                window: key.element, pid: key.pid, frame: current, snapshot: snapshot)
        }

        func readDockLines() -> [WindowPlacementEngine.DockLine] {
            latest = AXScreens.Snapshot()
            let observed = dockShrinkGuard.discover(latest, on: host.id)
            if !observed.isEmpty || !latest.preferences.allowsBottomEpisode { lines = observed }
            return lines
        }

        guard
            var applied = surface.write(
                placement, current: current, canResize: canResize, canvas: canvas,
                geometry: snapshot.geometry, dockLines: readDockLines)
        else { return false }

        // A new chain whose first slot changed nothing was already there.
        if continued == nil, cycleLength > 1,
            applied.approximatelyEquals(current, tolerance: WindowActionMemory<WindowKey>.tolerance)
        {
            var candidate = input
            candidate.step = (input.step + 1) % cycleLength
            if let next = WindowPlacementEngine.placement(for: candidate),
                let landed = surface.write(
                    next, current: applied, canResize: canResize, canvas: canvas,
                    geometry: snapshot.geometry, dockLines: readDockLines)
            {
                input = candidate
                placement = next
                applied = landed
            }
        }

        if case .external(let key) = focused.key {
            if !canResize { _ = readDockLines() }
            dockShrinkGuard.didPlace(
                id: windowID, window: key.element, pid: key.pid, placement: placement, applied: applied,
                canResize: canResize, snapshot: latest, lines: lines)
        }
        let expected = canResize ? placement.frame : placement.anchor.place(current.size, in: placement.frame)
        let short = expected.height - applied.height
        let upward = expected.minY - applied.minY
        if short > AXWindowAccess.clampTolerance || upward > AXWindowAccess.clampTolerance {
            let detail = "\(command.rawValue) asked \(expected), landed \(applied), height loss \(short), up \(upward) pt"
            Self.logger.notice("\(detail, privacy: .public)")
        }

        let landedOn =
            WindowPlacementEngine.screen(containing: applied, in: screens)?.id
            ?? placement.screenID
        memory.commit(
            key: focused.key, command: command, step: input.step, appliedFrame: applied,
            screenID: landedOn, now: now)
        return !applied.equalTo(current)
    }
}
