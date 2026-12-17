import AppKit
import os
@preconcurrency import ApplicationServices

/// Undoes macOS or an app fitting a window above a hidden Dock. docs/features/window-management.md
@MainActor
final class DockShrinkGuard {
    /// The observer's refcon points here unretained, so `watches` owns it until `drop`.
    @MainActor
    private final class Watch {
        weak var owner: DockShrinkGuard?
        let pid: pid_t
        let window: AXUIElement
        var held: CGRect
        var exactHeld: Bool
        let anchor: WindowPlacementEngine.Anchor
        let canResize: Bool
        var observer: AXObserver?
        var restores: [Date] = []
        var settle: Task<Void, Never>?

        init(
            owner: DockShrinkGuard, pid: pid_t, window: AXUIElement, held: CGRect, exactHeld: Bool,
            anchor: WindowPlacementEngine.Anchor, canResize: Bool
        ) {
            self.owner = owner
            self.pid = pid
            self.window = window
            self.held = held
            self.exactHeld = exactHeld
            self.anchor = anchor
            self.canResize = canResize
        }
    }

    /// Pre-shrink frame of an episode window touching the display's bottom Dock band.
    private struct EpisodeWindow {
        let pid: pid_t
        var frame: CGRect
        let displayID: Int
    }

    /// A window seen shortened during a bottom Dock episode, kept until restored or superseded.
    private struct Shortened {
        let pid: pid_t
        let before: CGRect
        let displayID: Int
        let notedAt: Date
        var restores: [Date] = []
    }

    private enum RestoreOutcome { case done, verify, mouseHeld }

    /// Lets a Dock transition finish, so the restore lands after the app's last re-fit.
    private static let settleDelay = Duration.milliseconds(500)
    /// Follow-up check after a Dock reveal clears (~0.6 s after `visibleFrame` resets).
    private static let verifyDelay = Duration.milliseconds(1200)
    private static let mouseReleasePoll = Duration.milliseconds(200)
    private static let mouseHoldLimit = 25
    private static let episodePollInterval = Duration.seconds(2)
    /// An app that re-applies the shrink this often wins; fighting it would only jitter.
    private static let restoreLimit = 2
    private static let insistenceWindow: TimeInterval = 10
    private static let shortenedExpiry: TimeInterval = 600
    private static let capacity = 64

    private let logger = Logger(subsystem: "com.tinycast.app", category: "window-management")
    private var isEnabled = false
    /// Oldest first, so the one evicted past `capacity` is always `watches[0]`.
    private var watches: [Watch] = []
    private var tokens: [NotificationToken] = []
    private var knownScreens: [WindowPlacementEngine.Screen] = []
    /// Display ID → bottom Dock reservation in points while an episode stands.
    private var activeReservations: [Int: CGFloat] = [:]
    private var episodeWindows: [Int: EpisodeWindow] = [:]
    private var shortened: [Int: Shortened] = [:]
    private var episodePoll: Task<Void, Never>?
    private var episodeRestoreTask: Task<Void, Never>?
    private var needsEpisodeRestorePass = false

    isolated deinit {
        episodePoll?.cancel()
        episodeRestoreTask?.cancel()
        while let watch = watches.last { drop(watch) }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        guard enabled else {
            episodePoll?.cancel()
            episodePoll = nil
            episodeRestoreTask?.cancel()
            episodeRestoreTask = nil
            needsEpisodeRestorePass = false
            while let watch = watches.last { drop(watch) }
            tokens.removeAll()
            knownScreens.removeAll()
            activeReservations.removeAll()
            episodeWindows.removeAll()
            shortened.removeAll()
            return
        }

        let appCenter = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        tokens = [
            NotificationToken(
                appCenter.addObserver(
                    forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.screensChanged() }
                }, center: appCenter),
            NotificationToken(
                workspace.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification, object: nil,
                    queue: .main
                ) { [weak self] note in
                    let app =
                        note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    guard let pid = app?.processIdentifier else { return }
                    Task { @MainActor [weak self] in self?.appActivated(pid: pid) }
                }, center: workspace),
            NotificationToken(
                workspace.addObserver(
                    forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.spaceChanged() }
                }, center: workspace),
        ]
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            tokens.append(
                NotificationToken(
                    workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                        Task { @MainActor [weak self] in self?.screensChanged() }
                    }, center: workspace))
        }
        // Defer initial screen read off AppCore.start() so launch stays free of WindowServer IPC.
        Task { @MainActor [weak self] in self?.screensChanged() }
    }

    /// Holds `frame` until the window is changed some other way, closed, or placed again.
    func hold(
        _ frame: CGRect, anchor: WindowPlacementEngine.Anchor, of window: AXUIElement, pid: pid_t,
        canResize: Bool = true, exactHeld: Bool = true
    ) {
        guard isEnabled else { return }
        release(window)
        let watch = Watch(
            owner: self, pid: pid, window: window, held: frame, exactHeld: exactHeld,
            anchor: anchor, canResize: canResize)
        watch.observer = AXWindowAccess.observe(
            window, pid: pid, callback: Self.windowChanged,
            refcon: Unmanaged.passUnretained(watch).toOpaque())
        guard watch.observer != nil else { return }
        watches.append(watch)
        if watches.count > Self.capacity { drop(watches[0]) }
    }

    /// Syncs episode frames after our own placement so a command never reads as a Dock shrink.
    func didPlace(pid: pid_t, from oldFrame: CGRect, to newFrame: CGRect) {
        guard isEnabled else { return }
        let tolerance = AXWindowAccess.clampTolerance
        shortened = shortened.filter { _, entry in
            guard entry.pid == pid else { return true }
            return !entry.before.approximatelyEquals(oldFrame, tolerance: tolerance)
                && !entry.before.approximatelyEquals(newFrame, tolerance: tolerance)
                && WindowPlacementEngine.heldFrameChange(
                    from: entry.before, to: oldFrame, tolerance: tolerance) != .dockShrink
        }
        guard !episodeWindows.isEmpty else { return }
        let matchingIDs = episodeWindows.compactMap { id, entry -> Int? in
            guard entry.pid == pid else { return nil }
            let matches =
                entry.frame.approximatelyEquals(oldFrame, tolerance: tolerance)
                || WindowPlacementEngine.heldFrameChange(
                    from: entry.frame, to: oldFrame, tolerance: tolerance) == .dockShrink
            return matches ? id : nil
        }
        guard !matchingIDs.isEmpty else { return }
        let screens: [WindowPlacementEngine.Screen]
        if knownScreens.isEmpty {
            let raw = NSScreen.screens
            screens = AXScreens.converted(raw, geometry: AXGeometry(screens: raw))
        } else {
            screens = knownScreens
        }
        let host = WindowPlacementEngine.screen(containing: newFrame, in: screens)
        for id in matchingIDs {
            if let host, WindowPlacementEngine.touchesBottomDockZone(newFrame, on: host) {
                episodeWindows[id] = EpisodeWindow(pid: pid, frame: newFrame, displayID: host.id)
            } else {
                episodeWindows.removeValue(forKey: id)
            }
        }
    }

    func release(_ window: AXUIElement) {
        watches.filter { CFEqual($0.window, window) }.forEach(drop)
    }

    func release(pid: pid_t) {
        watches.filter { $0.pid == pid }.forEach(drop)
        shortened = shortened.filter { $0.value.pid != pid }
        episodeWindows = episodeWindows.filter { $0.value.pid != pid }
    }

    private func drop(_ watch: Watch) {
        watch.settle?.cancel()
        if let observer = watch.observer {
            AXWindowAccess.stopObserving(watch.window, with: observer)
        }
        watches.removeAll { $0 === watch }
    }

    // MARK: - Held windows

    /// Delivered on the main run loop, but a C callback still reaches the actor only by a hop.
    private nonisolated static let windowChanged: AXObserverCallback = { _, _, name, refcon in
        guard let refcon else { return }
        let watch = Unmanaged<Watch>.fromOpaque(refcon).takeUnretainedValue()
        let notification = name as String
        Task { @MainActor in watch.owner?.windowChanged(watch, notification: notification) }
    }

    private func windowChanged(_ watch: Watch, notification: String) {
        guard isEnabled, watches.contains(where: { $0 === watch }) else { return }
        guard notification != kAXUIElementDestroyedNotification else { return drop(watch) }
        // Minimizing or hiding is not a resize away from the tile; wait until it returns.
        if AXWindowAccess.isMinimized(watch.window) { return }
        let current: CGRect
        do {
            current = try AXWindowAccess.readFrame(of: watch.window)
        } catch {
            if NSRunningApplication(processIdentifier: watch.pid)?.isHidden == true { return }
            if retry(error, pid: watch.pid, finalPass: false) {
                if watch.settle == nil { scheduleRestore(watch, retryingRead: true) }
            } else {
                drop(watch)
            }
            return
        }

        switch WindowPlacementEngine.heldFrameChange(
            from: watch.held, to: current, tolerance: AXWindowAccess.clampTolerance)
        {
        case .unchanged:
            return
        case .other:
            drop(watch)
        case .dockShrink:
            if Self.isPointerOnWindow(current) { return drop(watch) }
            // Check live: a silent reservation would otherwise burn through the restore limit.
            if AXScreens.bottomDockReservation(for: watch.held) > 0 {
                screensChanged()
                return
            }
            scheduleRestore(watch)
        }
    }

    private func checkWatch(_ watch: Watch) {
        guard watch.settle == nil,
            AXScreens.bottomDockReservation(for: watch.held) == 0,
            let app = NSRunningApplication(processIdentifier: watch.pid), Permissions.canControl(app),
            !AXWindowAccess.isMinimized(watch.window)
        else { return }
        let current: CGRect
        do {
            current = try AXWindowAccess.readFrame(of: watch.window)
        } catch {
            if retry(error, pid: watch.pid, finalPass: false) { scheduleRestore(watch, retryingRead: true) }
            return
        }
        guard WindowPlacementEngine.heldFrameChange(
                from: watch.held, to: current, tolerance: AXWindowAccess.clampTolerance)
                == .dockShrink
        else { return }
        if Self.isPointerOnWindow(current) { return drop(watch) }
        scheduleRestore(watch)
    }

    private func scheduleRestore(_ watch: Watch, retryingRead: Bool = false) {
        watch.settle?.cancel()
        watch.settle = Task { [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard let self, !Task.isCancelled, await Self.waitUntilMouseUp() else {
                if !Task.isCancelled { watch.settle = nil }
                return
            }
            var outcome = restore(watch, finalPass: false, retryingRead: retryingRead)
            if outcome == .mouseHeld {
                guard await Self.waitUntilMouseUp() else {
                    if !Task.isCancelled { watch.settle = nil }
                    return
                }
                outcome = restore(watch, finalPass: false, retryingRead: retryingRead)
            }
            guard outcome == .verify else {
                if !Task.isCancelled { watch.settle = nil }
                return
            }
            try? await Task.sleep(for: Self.verifyDelay)
            guard !Task.isCancelled, await Self.waitUntilMouseUp() else {
                if !Task.isCancelled { watch.settle = nil }
                return
            }
            if restore(watch, finalPass: true) == .mouseHeld, await Self.waitUntilMouseUp() {
                _ = restore(watch, finalPass: true)
            }
            if !Task.isCancelled { watch.settle = nil }
        }
    }

    private func restore(
        _ watch: Watch, finalPass: Bool, retryingRead: Bool = false
    ) -> RestoreOutcome {
        guard isEnabled, watches.contains(where: { $0 === watch }),
            let app = NSRunningApplication(processIdentifier: watch.pid), Permissions.canControl(app),
            AXScreens.bottomDockReservation(for: watch.held) == 0
        else { return .done }
        let current: CGRect
        do {
            guard try AXWindowAccess.canRestore(watch.window) else { return .done }
            current = try AXWindowAccess.readFrame(of: watch.window)
        } catch {
            return retry(error, pid: watch.pid, finalPass: finalPass || retryingRead) ? .verify : .done
        }
        guard WindowPlacementEngine.heldFrameChange(
                from: watch.held, to: current, tolerance: AXWindowAccess.clampTolerance)
                == .dockShrink
        else { return .done }

        if Self.isPointerOnWindow(current) {
            drop(watch)
            return .done
        }
        guard NSEvent.pressedMouseButtons == 0 else { return .mouseHeld }

        let now = Date()
        watch.restores.removeAll { now.timeIntervalSince($0) > Self.insistenceWindow }
        guard watch.restores.count < Self.restoreLimit else {
            logger.notice(
                "Stopped holding pid \(watch.pid, privacy: .public)'s window over the Dock: the app insists"
            )
            drop(watch)
            return .done
        }
        watch.restores.append(now)
        let landed = write(
            watch.held, anchor: watch.anchor, to: watch.window, pid: watch.pid, current: current,
            canResize: watch.canResize)
        if let landed, !watch.exactHeld {
            let matchedFull =
                WindowPlacementEngine.heldFrameChange(
                    from: watch.held, to: landed, tolerance: AXWindowAccess.clampTolerance)
                == .unchanged
            if matchedFull || (finalPass && landed.maxY > current.maxY + AXWindowAccess.clampTolerance) {
                watch.held = landed
                watch.exactHeld = true
            }
        }
        return finalPass ? .done : .verify
    }

    private func write(
        _ frame: CGRect, anchor: WindowPlacementEngine.Anchor, to window: AXUIElement, pid: pid_t,
        current: CGRect, canResize: Bool
    ) -> CGRect? {
        let application = AXWindowAccess.application(for: pid)
        let restoreEnhancedUI = AXWindowAccess.suppressEnhancedUserInterface(on: application)
        defer { restoreEnhancedUI() }
        guard NSEvent.pressedMouseButtons == 0 else { return nil }
        let landed = AXWindowAccess.write(
            frame, anchor: anchor, to: window, current: current, canResize: canResize, canvas: nil)
        let detail = "pid \(pid) from \(current) requested \(frame)"
        do {
            let actual: CGRect
            if let landed {
                actual = landed
            } else {
                actual = try AXWindowAccess.readFrame(of: window)
            }
            let matched = actual.approximatelyEquals(frame, tolerance: AXWindowAccess.clampTolerance)
            let result = "\(detail) actual \(actual) matched \(matched)"
            logger.notice("Dock restore \(result, privacy: .public)")
        } catch {
            let failure = "\(detail) actual unavailable, \(error.attribute) AX \(error.status.rawValue)"
            logger.notice("Dock restore \(failure, privacy: .public)")
        }
        return landed
    }

    private func retry(
        _ error: AXWindowAccess.ReadFailure, pid: pid_t, finalPass: Bool
    ) -> Bool {
        let retry = error.retry(finalPass: finalPass)
        let detail = "pid \(pid) \(error.attribute) AX \(error.status.rawValue), retry \(retry)"
        logger.notice("Dock read failed \(detail, privacy: .public)")
        return retry
    }

    // MARK: - Episodes

    private func screensChanged() {
        guard isEnabled else { return }
        let screens = NSScreen.screens
        let geometry = AXGeometry(screens: screens)
        let converted = AXScreens.converted(screens, geometry: geometry)

        if !knownScreens.isEmpty {
            let changedIDs = Set(
                knownScreens.compactMap { previous -> Int? in
                    let current = converted.first { $0.id == previous.id }
                    return current?.frame == previous.frame ? nil : previous.id
                })
            if !changedIDs.isEmpty {
                for watch in watches {
                    if let host = WindowPlacementEngine.screen(
                        containing: watch.held, in: knownScreens),
                        changedIDs.contains(host.id)
                    {
                        drop(watch)
                    }
                }
                episodeWindows = episodeWindows.filter { !changedIDs.contains($0.value.displayID) }
                shortened = shortened.filter { !changedIDs.contains($0.value.displayID) }
            }
        }
        knownScreens = converted

        let newReservations = AXScreens.bottomDockReservations(screens: screens, converted: converted)
        let oldIDs = Set(activeReservations.keys)
        let newIDs = Set(newReservations.keys)
        let began = newIDs.subtracting(oldIDs)
        let ended = oldIDs.subtracting(newIDs)
        activeReservations = newReservations

        guard Permissions.isAccessibilityTrusted() else {
            if activeReservations.isEmpty {
                episodePoll?.cancel()
                episodePoll = nil
            }
            return
        }

        if !began.isEmpty {
            for (id, window) in Self.onScreenWindows() {
                guard episodeWindows[id] == nil,
                    let host = WindowPlacementEngine.screen(containing: window.frame, in: converted),
                    began.contains(host.id),
                    WindowPlacementEngine.touchesBottomDockZone(window.frame, on: host)
                else { continue }
                episodeWindows[id] = EpisodeWindow(
                    pid: window.pid, frame: window.frame, displayID: host.id)
            }
            logger.notice(
                "The Dock reserved its space; watching \(self.episodeWindows.count, privacy: .public) windows"
            )
            if episodePoll == nil {
                episodePoll = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: Self.episodePollInterval)
                        guard let self, !Task.isCancelled, self.isEnabled,
                            !self.activeReservations.isEmpty
                        else { return }
                        self.noteShortened()
                    }
                }
            }
        }

        if activeReservations.isEmpty {
            episodePoll?.cancel()
            episodePoll = nil
        }

        if !ended.isEmpty {
            noteShortened()
            episodeWindows = episodeWindows.filter { !ended.contains($0.value.displayID) }
            let counts = "\(shortened.count) shortened, \(watches.count) held"
            logger.notice("The Dock let go; \(counts, privacy: .public) windows to check")
            for watch in watches { checkWatch(watch) }
            if hasUnblockedShortened { scheduleEpisodeRestore() }
        }
    }

    private func appActivated(pid: pid_t) {
        guard isEnabled, Permissions.isAccessibilityTrusted() else { return }
        screensChanged()
        if !activeReservations.isEmpty { noteShortened() }
        for watch in watches where watch.pid == pid { checkWatch(watch) }
        if shortened.values.contains(where: { $0.pid == pid && activeReservations[$0.displayID] == nil }) {
            scheduleEpisodeRestore()
        }
    }

    private func spaceChanged() {
        guard isEnabled, Permissions.isAccessibilityTrusted() else { return }
        screensChanged()
        if !activeReservations.isEmpty { noteShortened() }
        for watch in watches { checkWatch(watch) }
        if hasUnblockedShortened { scheduleEpisodeRestore() }
    }

    private var hasUnblockedShortened: Bool {
        shortened.values.contains { activeReservations[$0.displayID] == nil }
    }

    /// Apps re-fit lazily, often only on activation, so the whole episode is watched.
    private func noteShortened() {
        guard !episodeWindows.isEmpty else { return }
        let pointer = AXGeometry(screens: NSScreen.screens).flip(NSEvent.mouseLocation)
        let mouseDown = NSEvent.pressedMouseButtons != 0
        let tolerance = AXWindowAccess.clampTolerance

        for (id, window) in Self.onScreenWindows() {
            guard let before = episodeWindows[id], before.pid == window.pid else { continue }
            switch WindowPlacementEngine.heldFrameChange(
                from: before.frame, to: window.frame, tolerance: tolerance)
            {
            case .unchanged:
                shortened.removeValue(forKey: id)
            case .other:
                shortened.removeValue(forKey: id)
                episodeWindows.removeValue(forKey: id)
            case .dockShrink:
                if mouseDown && WindowPlacementEngine.isPointerOnWindow(pointer, frame: window.frame) {
                    shortened.removeValue(forKey: id)
                    episodeWindows.removeValue(forKey: id)
                    continue
                }
                if shortened[id] == nil {
                    shortened[id] = Shortened(
                        pid: window.pid, before: before.frame, displayID: before.displayID,
                        notedAt: Date())
                    let lift = Int(before.frame.maxY - window.frame.maxY)
                    let pid = window.pid
                    logger.notice(
                        "Saw pid \(pid, privacy: .public)'s window shortened \(lift, privacy: .public) pt to the Dock's line"
                    )
                }
            }
        }
        while shortened.count > Self.capacity {
            guard let oldest = shortened.min(by: { $0.value.notedAt < $1.value.notedAt })?.key
            else { break }
            shortened.removeValue(forKey: oldest)
        }
    }

    private func scheduleEpisodeRestore() {
        if episodeRestoreTask != nil {
            needsEpisodeRestorePass = true
            return
        }
        episodeRestoreTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                needsEpisodeRestorePass = false
                try? await Task.sleep(for: Self.settleDelay)
                guard !Task.isCancelled, isEnabled, await Self.waitUntilMouseUp() else { break }
                if restoreShortened(finalPass: false) {
                    try? await Task.sleep(for: Self.verifyDelay)
                    guard !Task.isCancelled, isEnabled, await Self.waitUntilMouseUp() else { break }
                    _ = restoreShortened(finalPass: true)
                }
            } while !Task.isCancelled && isEnabled && needsEpisodeRestorePass && hasUnblockedShortened
            if !Task.isCancelled { episodeRestoreTask = nil }
        }
    }

    private func restoreShortened(finalPass: Bool) -> Bool {
        guard isEnabled, Permissions.isAccessibilityTrusted(), !shortened.isEmpty else { return false }
        let now = Date()
        shortened = shortened.filter { now.timeIntervalSince($0.value.notedAt) <= Self.shortenedExpiry }
        guard !shortened.isEmpty else { return false }

        guard let existing = Self.existingWindowIDs() else {
            logger.notice("Dock restore could not read the WindowServer list")
            return !finalPass
        }
        shortened = shortened.filter { existing.contains($0.key) }
        guard !shortened.isEmpty else { return false }

        let onScreen = Self.onScreenWindows()
        let tolerance = AXWindowAccess.clampTolerance
        var needsVerification = false

        for (id, var entry) in shortened {
            // Off-Space, minimized or hidden: keep waiting until activation or a Space switch.
            guard let live = onScreen[id] else { continue }
            guard live.pid == entry.pid else {
                shortened.removeValue(forKey: id)
                continue
            }
            guard AXScreens.bottomDockReservation(for: entry.before) == 0 else { continue }

            switch WindowPlacementEngine.heldFrameChange(
                from: entry.before, to: live.frame, tolerance: tolerance)
            {
            case .unchanged, .other:
                shortened.removeValue(forKey: id)
            case .dockShrink:
                if Self.isPointerOnWindow(live.frame) {
                    shortened.removeValue(forKey: id)
                    continue
                }
                entry.restores.removeAll { now.timeIntervalSince($0) > Self.insistenceWindow }
                guard entry.restores.count < Self.restoreLimit else {
                    logger.notice(
                        "Stopped putting back pid \(entry.pid, privacy: .public)'s window: the app insists"
                    )
                    shortened.removeValue(forKey: id)
                    continue
                }
                guard let app = NSRunningApplication(processIdentifier: entry.pid),
                    Permissions.canControl(app)
                else {
                    logger.notice("Dock restore skipped, no access to pid \(entry.pid, privacy: .public)")
                    shortened.removeValue(forKey: id)
                    continue
                }
                let element: AXUIElement
                do {
                    guard let window = try AXWindowAccess.episodeWindow(
                        pid: entry.pid, id: id, frame: live.frame)
                    else {
                        logger.notice("No unique AX match for Dock window \(id, privacy: .public)")
                        shortened.removeValue(forKey: id)
                        continue
                    }
                    guard !isWatched(window) else {
                        shortened.removeValue(forKey: id)
                        continue
                    }
                    element = window
                } catch {
                    if retry(error, pid: entry.pid, finalPass: finalPass) {
                        needsVerification = true
                    } else {
                        shortened.removeValue(forKey: id)
                    }
                    continue
                }
                let canResize = AXWindowAccess.isSettable(kAXSizeAttribute, on: element)
                guard NSEvent.pressedMouseButtons == 0 else {
                    needsVerification = true
                    if finalPass { needsEpisodeRestorePass = true }
                    continue
                }
                entry.restores.append(now)
                let landed = write(
                    entry.before, anchor: .topLeading, to: element, pid: entry.pid,
                    current: live.frame, canResize: canResize)
                needsVerification = true
                let settled =
                    landed.map {
                        WindowPlacementEngine.heldFrameChange(
                            from: entry.before, to: $0, tolerance: tolerance) == .unchanged
                    } ?? false
                if finalPass && (settled || entry.restores.count >= Self.restoreLimit) {
                    shortened.removeValue(forKey: id)
                } else {
                    shortened[id] = entry
                }
            }
        }
        return needsVerification
    }

    private func isWatched(_ window: AXUIElement) -> Bool {
        watches.contains { CFEqual($0.window, window) }
    }

    // MARK: - Window readings

    /// Waits for an active mouse drag or Dock click to finish before writing any AX frame.
    private static func waitUntilMouseUp() async -> Bool {
        for _ in 0..<mouseHoldLimit {
            if Task.isCancelled { return false }
            if NSEvent.pressedMouseButtons == 0 { return true }
            try? await Task.sleep(for: mouseReleasePoll)
        }
        return !Task.isCancelled && NSEvent.pressedMouseButtons == 0
    }

    private static func isPointerOnWindow(_ frame: CGRect) -> Bool {
        guard NSEvent.pressedMouseButtons != 0 else { return false }
        let pointer = AXGeometry(screens: NSScreen.screens).flip(NSEvent.mouseLocation)
        return WindowPlacementEngine.isPointerOnWindow(pointer, frame: frame)
    }

    /// Layer-0 windows of other apps, in the same top-left space AX reports.
    private static func onScreenWindows() -> [Int: (pid: pid_t, frame: CGRect)] {
        let own = ProcessInfo.processInfo.processIdentifier
        guard
            let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
                as? [[String: Any]]
        else { return [:] }
        var windows: [Int: (pid: pid_t, frame: CGRect)] = [:]
        for info in list {
            guard let id = info[kCGWindowNumber as String] as? Int,
                info[kCGWindowLayer as String] as? Int == 0,
                let pid = info[kCGWindowOwnerPID as String] as? Int32, pid != own,
                let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                let frame = CGRect(dictionaryRepresentation: bounds),
                frame.width > 50, frame.height > 50
            else { continue }
            windows[id] = (pid, frame)
        }
        return windows
    }

    /// Window numbers that still exist across Spaces, hidden apps and minimized tiles.
    private static func existingWindowIDs() -> Set<Int>? {
        guard
            let list = CGWindowListCopyWindowInfo(
                [.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        var ids = Set<Int>()
        for info in list {
            if info[kCGWindowLayer as String] as? Int == 0,
                let id = info[kCGWindowNumber as String] as? Int
            {
                ids.insert(id)
            }
        }
        return ids
    }
}
