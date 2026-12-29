import AppKit
import os
@preconcurrency import ApplicationServices

@MainActor
final class DockShrinkGuard {
    private typealias Engine = WindowPlacementEngine
    private typealias Recovery = Engine.DockRecovery

    /// The observer borrows its refcon until the run-loop source is removed.
    @MainActor
    private final class Watch {
        weak var owner: DockShrinkGuard?
        let id: CGWindowID
        let window: AXUIElement
        let app: NSRunningApplication
        let anchor: WindowPlacementEngine.Anchor
        let canResize: Bool
        var observer: AXObserver?

        init(
            owner: DockShrinkGuard, id: CGWindowID, window: AXUIElement, app: NSRunningApplication,
            anchor: WindowPlacementEngine.Anchor, canResize: Bool
        ) {
            self.owner = owner
            self.id = id
            self.window = window
            self.app = app
            self.anchor = anchor
            self.canResize = canResize
        }
    }

    private let logger = Logger(subsystem: "com.tinycast.app", category: "window-management")
    private let sampler: AXScreens.Sampler
    private var subscription: NotificationCenter.ObservationToken?
    private var state = Recovery()
    private var watches: [Watch] = []
    private var pending: [CGWindowID: ContinuousClock.Instant] = [:]
    private var verifying: Set<CGWindowID> = []
    private var waitingForMouseUp: Set<CGWindowID> = []
    private var restoreTask: Task<Void, Never>?
    private var observationTask: Task<Void, Never>?

    init(sampler: AXScreens.Sampler) {
        self.sampler = sampler
    }

    isolated deinit {
        setEnabled(false)
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != (subscription != nil) else { return }
        guard enabled else {
            if let subscription { NotificationCenter.default.removeObserver(subscription) }
            subscription = nil
            reset()
            return
        }
        subscription = NotificationCenter.default.addObserver(
            of: sampler, for: AXScreens.Sample.self
        ) { [weak self] sample in
            self?.observe(sample)
        }
        // At launch the shared sampler already has a first observation queued.
        scheduleObservation()
    }

    private func reset() {
        observationTask?.cancel()
        observationTask = nil
        restoreTask?.cancel()
        restoreTask = nil
        pending.removeAll()
        verifying.removeAll()
        waitingForMouseUp.removeAll()
        while let watch = watches.last { drop(watch) }
        state = Recovery()
    }

    func release(pid: pid_t) {
        for (id, record) in state.records where record.before.pid == pid { release(id) }
        state.release(pid: pid)
    }

    private func release(_ id: CGWindowID) {
        state.release(id)
        pending[id] = nil
        verifying.remove(id)
        waitingForMouseUp.remove(id)
        if let watch = watches.first(where: { $0.id == id }) { drop(watch) }
    }

    private func drop(_ watch: Watch) {
        if let observer = watch.observer {
            AXWindowAccess.stopObserving(watch.window, with: observer)
        }
        watches.removeAll { $0 === watch }
    }

    // MARK: - Commands

    func prepare(
        window: AXUIElement, pid: pid_t, frame: CGRect, snapshot: AXScreens.Snapshot
    ) -> CGWindowID? {
        guard subscription != nil else { return nil }
        let id: CGWindowID?
        if AXWindowAccess.hasWindowNumbers {
            id = try? AXWindowAccess.windowID(of: window)
        } else {
            let visible = AXScreens.windows(on: snapshot.screens)?.visible ?? [:]
            id = Recovery.uniqueID(in: visible, pid: pid, frame: frame)
        }
        if let id { release(id) }
        if let old = watches.first(where: { CFEqual($0.window, window) }) { release(old.id) }
        return id
    }

    func discover(_ snapshot: AXScreens.Snapshot, on display: Int) -> [WindowPlacementEngine.DockLine] {
        guard subscription != nil else { return [] }
        guard snapshot.preferences.allowsBottomEpisode else {
            reset()
            // Nothing to recover from a pinned Dock, but windows still stop at its edge.
            guard let pinned = snapshot.displays.first(where: { $0.screen.id == display }) else { return [] }
            return Engine.pinnedLines(on: pinned.screen, inset: pinned.bottomInset)
        }
        if snapshot.bottomDockReservations != state.activeReservations || snapshot.screens != state.screens {
            observe(AXScreens.Sample(.poll, snapshot: snapshot))
        }
        return state.activeReservations[display] == nil ? [] : state.lines(on: display)
    }

    func didPlace(
        id: CGWindowID?, window: AXUIElement, pid: pid_t, placement: WindowPlacementEngine.Placement,
        applied: CGRect, canResize: Bool, snapshot: AXScreens.Snapshot, lines: [WindowPlacementEngine.DockLine]
    ) {
        guard subscription != nil, let id else { return }
        release(id)
        guard snapshot.preferences.allowsBottomEpisode,
            let host = Engine.screen(containing: applied, in: snapshot.screens), host.id == placement.screenID,
            placement.frame.maxY >= host.usableFrame.maxY - Engine.tolerance,
            let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated
        else { return }

        let clamped = Engine.clampedHoldFrame(
            asked: placement.frame, applied: applied, anchor: placement.anchor, canResize: canResize,
            lines: lines, tolerance: Engine.tolerance)
        let hold = Recovery.Window(pid: pid, displayID: host.id, frame: clamped ?? applied)
        state.didPlace(id: id, hold: hold, clamped: clamped != nil)
        let watch = Watch(
            owner: self, id: id, window: window, app: app, anchor: placement.anchor, canResize: canResize)
        watches.append(watch)
        if watches.count > 64 { release(watches[0].id) }
        // An observer is an accelerator. The shared samples can still recover a clamped command.
        watch.observer = AXWindowAccess.observe(
            window, pid: pid, callback: Self.windowChanged,
            refcon: Unmanaged.passUnretained(watch).toOpaque())
        if clamped != nil, state.activeReservations[host.id] == nil { schedule(id) }
    }

    // MARK: - Observations

    private nonisolated static let windowChanged: AXObserverCallback = { _, _, name, refcon in
        guard let refcon else { return }
        let watch = Unmanaged<Watch>.fromOpaque(refcon).takeUnretainedValue()
        let notification = name as String
        Task { @MainActor in
            guard let owner = watch.owner, owner.watches.contains(where: { $0 === watch }) else { return }
            if notification == kAXUIElementDestroyedNotification {
                owner.release(watch.id)
            } else if notification == kAXWindowDeminiaturizedNotification {
                let pid = watch.app.processIdentifier
                owner.observe(AXScreens.Sample(.activated(pid), snapshot: AXScreens.Snapshot()))
            } else {
                owner.scheduleObservation()
            }
        }
    }

    private func scheduleObservation() {
        guard observationTask == nil else { return }
        observationTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            observationTask = nil
            observe(AXScreens.Sample(.poll, snapshot: AXScreens.Snapshot()))
        }
    }

    private func observe(_ sample: AXScreens.Sample) {
        guard subscription != nil else { return }
        observationTask?.cancel()
        observationTask = nil
        let snapshot = sample.snapshot
        guard snapshot.preferences.allowsBottomEpisode, Permissions.isAccessibilityTrusted() else {
            reset()
            return
        }
        switch sample.event {
        case .space, .wake: state.forgetBaseline()
        default: break
        }

        let previous = state.records
        let active = state.activeReservations
        let ended = state.poll(
            screens: snapshot.screens, reservations: snapshot.bottomDockReservations,
            windows: sample.windows?.visible, mouseDownAt: sample.buttons == 0 ? nil : sample.mouse,
            now: sample.time)
        if active != state.activeReservations {
            let detail = "bottom insets \(state.activeReservations), cleared \(ended), tracking \(state.records.count)"
            logger.notice("Dock transition \(detail, privacy: .public)")
        }
        for id in previous.keys where state.records[id] == nil { release(id) }
        for (id, record) in state.records where record.shortened {
            let display = record.before.displayID
            let changed = previous[id]?.shortened != true
            if changed {
                let detail = "pid \(record.before.pid) #\(id) on display \(display)"
                logger.notice("Saw window fit the Dock line \(detail, privacy: .public)")
            }
            guard state.activeReservations[display] == nil else { continue }
            let returned: Bool
            switch sample.event {
            case .activated(let pid): returned = record.before.pid == pid
            case .space, .wake: returned = true
            default: returned = false
            }
            let released = sample.buttons == 0 && waitingForMouseUp.remove(id) != nil
            if changed || ended.contains(display) || returned || released { schedule(id) }
        }
    }

    // MARK: - Recovery

    private func schedule(_ id: CGWindowID) {
        guard !verifying.contains(id), pending[id] == nil else { return }
        pending[id] = .now + .milliseconds(500)
        guard restoreTask == nil else { return }
        restoreTask = Task { [weak self] in
            while let next = self?.pending.values.min(), !Task.isCancelled {
                try? await Task.sleep(until: next, clock: .continuous)
                guard let self, !Task.isCancelled else { return }
                if await Self.waitUntilMouseUp() {
                    restorePass(final: false)
                    if !verifying.isEmpty {
                        try? await Task.sleep(for: .milliseconds(1200))
                        if await Self.waitUntilMouseUp() {
                            restorePass(final: true)
                        } else if !Task.isCancelled {
                            waitingForMouseUp.formUnion(verifying)
                        }
                    }
                } else if !Task.isCancelled {
                    waitingForMouseUp.formUnion(pending.keys)
                    pending.removeAll()
                }
                guard !Task.isCancelled else { return }
                verifying.removeAll()
            }
            if !Task.isCancelled { self?.restoreTask = nil }
        }
    }

    private static func waitUntilMouseUp() async -> Bool {
        for _ in 0..<25 {
            if Task.isCancelled { return false }
            if NSEvent.pressedMouseButtons == 0 { return true }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return !Task.isCancelled && NSEvent.pressedMouseButtons == 0
    }

    private func restorePass(final: Bool) {
        guard !Task.isCancelled else { return }
        let sample = AXScreens.Sample(.poll, snapshot: AXScreens.Snapshot())
        observe(sample)
        let ids = final ? verifying : Set(pending.filter { $0.value <= sample.time }.keys)
        if !final { for id in ids { pending[id] = nil } }
        guard let windows = sample.windows?.visible else {
            if !final { verifying.formUnion(ids) }
            return
        }
        for id in ids {
            guard let live = windows[id], state.canRestore(id, live: live) else { continue }
            let watch = watches.first { $0.id == id }
            let app = watch?.app ?? NSRunningApplication(processIdentifier: live.pid)
            guard let app, !app.isTerminated, app.processIdentifier == live.pid, Permissions.canControl(app)
            else {
                release(id)
                continue
            }
            guard !app.isHidden else { continue }
            do {
                let application = try AXWindowAccess.application(for: live.pid)
                guard AXWindowAccess.hasWindowNumbers
                    || Recovery.uniqueID(in: windows, pid: live.pid, frame: live.frame) == id,
                    let element = try AXWindowAccess.episodeWindow(in: application, id: id, frame: live.frame),
                    watch.map({ CFEqual($0.window, element) }) ?? true
                else {
                    if !final { verifying.insert(id) }
                    continue
                }
                write(id, live: live, watch: watch, window: element, application: application, app: app, final: final)
            } catch {
                let retry = error.retry(finalPass: final)
                let detail = "pid \(live.pid) \(error.attribute) AX \(error.status.rawValue), retry \(retry)"
                logger.notice("Dock read failed \(detail, privacy: .public)")
                if retry { verifying.insert(id) } else { release(id) }
            }
        }
    }

    private func write(
        _ id: CGWindowID, live: Recovery.Window, watch: Watch?, window: AXUIElement,
        application: AXUIElement, app: NSRunningApplication, final: Bool
    ) {
        guard let record = state.records[id], AXWindowAccess.isSettable(kAXPositionAttribute, on: window)
        else { return }
        let target = record.before.frame
        let canResize = (watch?.canResize ?? true) && AXWindowAccess.isSettable(kAXSizeAttribute, on: window)
        guard canResize || abs(target.height - live.frame.height) <= Engine.tolerance else { return }
        let restoreUI = canResize ? AXWindowAccess.suppressEnhancedUserInterface(on: application) : {}
        defer { restoreUI() }

        let snapshot = AXScreens.Snapshot()
        guard snapshot.preferences.allowsBottomEpisode, snapshot.screens == state.screens,
            snapshot.bottomDockReservations[live.displayID] == nil,
            snapshot.screens.contains(where: { $0.id == live.displayID }),
            let visible = AXScreens.windows(on: snapshot.screens)?.visible,
            let current = visible[id], current.frame.approximatelyEquals(live.frame, tolerance: Engine.tolerance),
            state.canRestore(id, live: current), !app.isTerminated, !app.isHidden,
            !target.approximatelyEquals(current.frame, tolerance: Engine.tolerance),
            AXWindowAccess.hasWindowNumbers || Recovery.uniqueID(in: visible, pid: live.pid, frame: current.frame) == id
        else { return }
        let mouseDown = NSEvent.pressedMouseButtons != 0
        guard state.beginAttempt(id, mouseDown: mouseDown, now: .now) else {
            if mouseDown {
                let pointer = snapshot.geometry.flip(NSEvent.mouseLocation)
                if Engine.isPointerOnWindow(pointer, frame: current.frame) {
                    release(id)
                } else {
                    waitingForMouseUp.insert(id)
                }
            } else {
                logger.notice("Stopped restoring #\(id, privacy: .public), the app insists")
                release(id)
            }
            return
        }
        // No canvas: this is the window's own earlier frame, which may hang off the display.
        let landed = AXWindowAccess.write(
            target, anchor: watch?.anchor ?? .topLeading, to: window, current: current.frame,
            canResize: canResize, canvas: nil,
            dockLines: { state.lines(on: live.displayID) })
        let detail = "pid \(live.pid) #\(id) from \(current.frame) requested \(target)"
        let actual = landed.map { String(describing: $0) } ?? "unavailable"
        logger.notice("Dock restore \(detail, privacy: .public) actual \(actual, privacy: .public)")
        if !final {
            verifying.insert(id)
        } else if let landed, state.records[id]?.attempts.count == 2,
            !landed.approximatelyEquals(target, tolerance: Engine.tolerance)
        {
            release(id)
        }
    }
}
