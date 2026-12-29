import AppKit

@main
@MainActor
struct DockRecoveryTests {
    typealias Failure = AXWindowAccess.ReadFailure
    typealias Engine = WindowPlacementEngine
    typealias Recovery = Engine.DockRecovery

    static func main() throws {
        testEpisodes()
        testOwnership()
        testDockEvidence()
        testLateRefits()
        testConstrainedCenter()
        testPinnedDock()
        testAnimatedRefit()

        for status: AXError in [.cannotComplete, .failure] {
            let transient = Failure(attribute: "AXWindows", status: status)
            precondition(transient.retry(finalPass: false))
            precondition(!transient.retry(finalPass: true))
        }
        for status: AXError in [.apiDisabled, .invalidUIElement, .attributeUnsupported, .noValue] {
            let permanent = Failure(attribute: "AXWindows", status: status)
            precondition(!permanent.retry(finalPass: false))
        }
        func lookup(_ ids: [Int], numbered: Bool) throws -> Int? {
            try AXWindowAccess.uniqueMatch(in: ids, id: 7, hasWindowNumbers: numbered) { id, expected in
                expected == nil || expected == id
            }
        }
        let exact = try lookup([6, 7], numbered: true)
        let gone = try lookup([6], numbered: true)
        let empty = try lookup([], numbered: false)
        let ambiguous = try lookup([6, 7], numbered: false)
        let unique = try lookup([7], numbered: false)
        precondition(exact == 7 && gone == nil && empty == nil && ambiguous == nil && unique == 7)
        func uncertain(_ id: Int, _: Int?) throws(Failure) -> Bool {
            if id == 7 { throw Failure(attribute: "AXSize", status: .cannotComplete) }
            return true
        }
        do {
            _ = try AXWindowAccess.uniqueMatch(in: [6, 7], id: 7, hasWindowNumbers: false, matches: uncertain)
            preconditionFailure("a failed read must not turn a partial match into a unique one")
        } catch {
            precondition(error.retry(finalPass: false) && error.attribute == "AXSize")
        }
    }

    static func testEpisodes() {
        let start = ContinuousClock.now
        let full = CGRect(x: 0, y: 30, width: 960, height: 1050)
        let screen = Engine.Screen(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), usableFrame: full)
        let before = Recovery.Window(pid: 7, displayID: 1, frame: full)
        var short = before
        short.frame.size.height -= 60
        var state = Recovery()
        state.poll(screens: [screen], reservations: [:], windows: [10: before, 11: before], now: start)
        state.poll(
            screens: [screen], reservations: [1: 60], windows: [10: short, 11: before],
            now: start + .seconds(2))
        precondition(state.records[10]?.before == before && state.records[10]?.shortened == true)
        precondition(!state.canRestore(10, live: short))
        state.poll(screens: [screen], reservations: [1: 67], windows: nil, now: start + .seconds(4))
        var refit = before
        refit.frame.size.height -= 67
        let end = start + .seconds(700)
        let ended = state.poll(screens: [screen], reservations: [:], windows: [11: refit], now: end)
        precondition(ended == [1] && state.activeReservations.isEmpty)
        precondition(state.canRestore(11, live: refit), "sample the last refit on the clearing tick")
        precondition(!state.canRestore(10, live: nil), "never restore off-Space")
        state.poll(screens: [screen], reservations: [:], windows: [10: short], now: end + .seconds(1))
        precondition(state.canRestore(10, live: short), "passive expiry starts when the inset clears")
        state.poll(screens: [screen], reservations: [:], windows: [:], now: end + .seconds(601))
        precondition(state.records.isEmpty)
        state.poll(screens: [screen], reservations: [:], windows: [10: before], now: end + .seconds(602))
        state.poll(screens: [screen], reservations: [1: 60], windows: [10: short], now: end + .seconds(606))
        precondition(state.records[10]?.shortened != true, "stale evidence cannot infer a height")
        state.poll(screens: [screen], reservations: [:], windows: nil, now: end + .seconds(608))
        precondition(state.activeReservations.isEmpty, "a failed CG list cannot hide silent clearance")
    }

    static func testOwnership() {
        let start = ContinuousClock.now
        let full = CGRect(x: 0, y: 30, width: 960, height: 1050)
        let screen = Engine.Screen(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), usableFrame: full)
        let before = Recovery.Window(pid: 7, displayID: 1, frame: full)
        var short = before
        short.frame.size.height -= 60
        let siblings: [CGWindowID: Recovery.Window] = [10: short, 11: short]
        var state = Recovery()
        state.poll(screens: [screen], reservations: [1: 60], windows: [10: before, 11: before], now: start)
        state.poll(screens: [screen], reservations: [1: 60], windows: siblings, now: start + .seconds(1))
        precondition(Recovery.uniqueID(in: siblings, pid: 7, frame: short.frame) == nil)
        precondition(Recovery.uniqueID(in: [10: short], pid: 7, frame: short.frame) == 10)
        state.didPlace(id: nil, hold: nil)
        precondition(state.records.count == 2)
        state.didPlace(id: 10, hold: before)
        state.poll(screens: [screen], reservations: [:], windows: siblings, now: start + .seconds(2))
        precondition(state.records[10]?.held == true && state.records[11]?.held == false)
        precondition(state.canRestore(10, live: short) && state.canRestore(11, live: short))
        var reused = short
        reused.pid = 8
        precondition(!state.canRestore(10, live: reused))
        state.release(10)
        precondition(state.records[10] == nil && state.records[11]?.shortened == true)
        let now = start + .seconds(3)
        precondition(!state.beginAttempt(11, mouseDown: true, now: now))
        precondition(state.beginAttempt(11, mouseDown: false, now: now))
        precondition(state.beginAttempt(11, mouseDown: false, now: now))
        precondition(!state.beginAttempt(11, mouseDown: false, now: now))
        state.didPlace(id: 10, hold: before)
        var changed = before
        changed.frame.size.height -= 8
        state.poll(screens: [screen], reservations: [:], windows: [10: changed], now: now)
        precondition(state.records[10] == nil, "release a stale hold on an unrelated change")
    }

    static func testDockEvidence() {
        precondition(!Engine.DockPreferences(autohide: false).reservesBottom(60))
        precondition(!Engine.DockPreferences(autohide: true, orientation: "left").reservesBottom(60))
        precondition(!Engine.DockPreferences(orientation: "right").reservesBottom(60))
        precondition(Engine.DockPreferences().reservesBottom(60))
        precondition(!Engine.DockPreferences(autohide: true).reservesBottom(2))
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let strip = CGRect(x: 30, y: 1020, width: 1400, height: 60)
        precondition(Engine.dockSurface(display, layer: 20, on: display) == .backdrop)
        precondition(Engine.dockSurface(strip, layer: 20, on: display) == .strip)
        precondition(Engine.dockSurface(strip.offsetBy(dx: 0, dy: -300), layer: 20, on: display) == .other)
    }

    static func testLateRefits() {
        let start = ContinuousClock.now
        let full = CGRect(x: 0, y: -1050, width: 960, height: 1050)
        let screens = [
            Engine.Screen(id: 1, frame: full, usableFrame: full),
            Engine.Screen(id: 2, frame: full.offsetBy(dx: 960, dy: 0), usableFrame: full.offsetBy(dx: 960, dy: 0))
        ]
        let before = Recovery.Window(pid: 7, displayID: 1, frame: full)
        var short = before
        short.frame.size.height -= 60
        var state = Recovery()
        state.poll(screens: screens, reservations: [1: 60, 2: 67], windows: [10: before, 11: before], now: start)
        state.didPlace(id: 12, hold: before, clamped: true)
        let ended = state.poll(
            screens: screens, reservations: [2: 67], windows: [10: before, 11: before], now: start + .seconds(2))
        precondition(ended == [1] && state.activeReservations == [2: 67])
        precondition(state.canRestore(12, live: short), "a command hold survives missing observer notifications")
        state.poll(
            screens: screens, reservations: [2: 67], windows: [10: short, 11: before],
            now: start + .seconds(3))
        precondition(state.canRestore(10, live: short), "match the old AX line on a late refit")
        state.poll(
            screens: screens, reservations: [2: 67], windows: [11: short],
            mouseDownAt: CGPoint(x: 500, y: -60), now: start + .seconds(4))
        precondition(state.records[11] == nil, "a drag cancels the repair")
        state.poll(screens: screens, reservations: [1: 60], windows: [10: short], now: start + .seconds(5))
        precondition(state.records[10] == nil, "a second episode discards the old intent")
        state.didPlace(id: 10, hold: before)
        state.poll(screens: [screens[1]], reservations: [:], windows: nil, now: start + .seconds(6))
        precondition(state.records.isEmpty, "unplugging the display retires its watches")
    }

    static func testConstrainedCenter() {
        let asked = CGRect(x: 240, y: 30, width: 1440, height: 1050)
        let first = CGRect(x: 240, y: 30, width: 1434, height: 990)
        let display = Engine.Screen(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), usableFrame: asked)
        let lines = [Engine.DockLine(screen: display, inset: 60)]
        let anchor = Engine.Anchor(horizontal: .center, vertical: .center)
        var landing = first
        var moves: [CGPoint] = []
        let writer = AXWindowAccess.FrameWrite(target: asked, anchor: anchor, canvas: display.frame)
        let result = writer.apply(
            from: CGRect(x: 10, y: 50, width: 600, height: 400), canResize: true, dockLines: { lines },
            position: { moves.append($0); landing.origin = $0; return true },
            size: { _ in true }, read: { landing })
        guard let corrected = result else { preconditionFailure("Center failed") }
        precondition(moves == [asked.origin, CGPoint(x: 243, y: 30)])
        precondition(corrected == CGRect(x: 243, y: 30, width: 1434, height: 990))
        let hold = Engine.clampedHoldFrame(
            asked: asked, applied: corrected, anchor: anchor, canResize: true, lines: lines, tolerance: 2)
        precondition(hold == CGRect(x: 243, y: 30, width: 1434, height: 1050))

        var sizes: [CGSize] = []
        let failed = writer.apply(
            from: display.frame, canResize: true, dockLines: { [] }, position: { _ in false },
            size: { sizes.append($0); return true }, read: { nil })
        precondition(failed == nil && sizes == [asked.size, display.frame.size], "roll back a failed move")

        let refused = writer.apply(
            from: display.frame, canResize: true, dockLines: { [] },
            position: { _ in preconditionFailure("a failed shrink must stop the step") },
            size: { _ in false }, read: { nil })
        precondition(refused == nil)

        var steps: [Engine.Setter] = []
        var reads = 0
        let drifted = writer.apply(
            from: display.frame, canResize: true, dockLines: { [] },
            position: { _ in steps.append(.position); return true },
            size: { _ in steps.append(.size); return true },
            read: {
                reads += 1
                return reads == 1 ? asked.offsetBy(dx: 50, dy: 10) : asked
            })
        precondition(drifted == asked && steps == [.size, .position] + Engine.fallback)

        let quarter = CGRect(x: 0, y: 555, width: 960, height: 525)
        let shifted = CGRect(x: 0, y: 495, width: 954, height: 525)
        var origins: [CGPoint] = []
        let bottom = AXWindowAccess.FrameWrite(
            target: quarter, anchor: .init(horizontal: .max, vertical: .max), canvas: display.frame)
        let placed = bottom.apply(
            from: display.frame, canResize: true, dockLines: { lines },
            position: { origins.append($0); return true }, size: { _ in true }, read: { shifted })
        precondition(placed == shifted && origins == [quarter.origin, CGPoint(x: 6, y: 495)])

        let hanging = CGRect(x: -300, y: 30, width: 960, height: 1050)
        var restored = hanging
        restored.size.height -= 60
        let recovered = AXWindowAccess.FrameWrite(target: hanging, anchor: .topLeading, canvas: nil).apply(
            from: restored, canResize: true, dockLines: { lines },
            position: { restored.origin = $0; return true }, size: { restored.size = $0; return true },
            read: { restored })
        precondition(recovered == hanging, "recovery leaves a window hanging off the display where it was")

        let small = CGRect(x: 10, y: 50, width: 600, height: 400)
        var moved = small
        let unsized = AXWindowAccess.FrameWrite(target: asked, anchor: .topLeading, canvas: display.frame).apply(
            from: small, canResize: true, dockLines: { [] },
            position: { moved.origin = $0; return true }, size: { _ in false }, read: { moved })
        precondition(unsized == CGRect(origin: asked.origin, size: small.size), "report a move whose resize failed")
    }

    /// The app keeps its bottom above the Dock; the tile must not be pushed back under it.
    static func testPinnedDock() {
        let usable = CGRect(x: 0, y: 30, width: 1920, height: 1050)
        let display = Engine.Screen(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), usableFrame: usable)
        precondition(Engine.pinnedLines(on: display, inset: 0).isEmpty, "a side Dock takes no bottom space")
        let lines = Engine.pinnedLines(on: display, inset: 70)
        for (command, step) in [(WindowCommand.ID.center, 0), (.quarter, 2), (.quarter, 3)] {
            var live = CGRect(x: 100, y: 100, width: 600, height: 400)
            guard let placement = Engine.placement(
                for: Engine.Input(command: command, windowFrame: live, screens: [display], step: step))
            else { preconditionFailure("no placement") }
            let landed = AXWindowAccess.FrameWrite(
                target: placement.frame, anchor: placement.anchor, canvas: usable
            ).apply(
                from: live, canResize: true, dockLines: { lines },
                position: { live.origin = $0; return true },
                size: {
                    live.size = CGSize(width: $0.width, height: min($0.height, 1010 - live.minY))
                    return true
                },
                read: { live })
            precondition(placement.frame.maxY == 1080 && landed?.maxY == 1010, "\(command) ends at the Dock")
            precondition(landed?.origin == placement.frame.origin, "\(command) keeps its place")
        }
    }

    static func testAnimatedRefit() {
        let start = ContinuousClock.now
        let full = CGRect(x: 0, y: 30, width: 960, height: 1050)
        let screen = Engine.Screen(id: 1, frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), usableFrame: full)
        let before = Recovery.Window(pid: 7, displayID: 1, frame: full)
        var partway = before
        partway.frame.size.height -= 30
        var short = before
        short.frame.size.height -= 60
        let onset: [CGWindowID: Recovery.Window] = [10: before, 11: before, 12: before]
        var state = Recovery()
        state.poll(screens: [screen], reservations: [1: 60], windows: onset, now: start)
        state.poll(
            screens: [screen], reservations: [1: 60], windows: [10: partway, 11: partway], now: start + .seconds(1))
        precondition(state.records[10]?.before == before, "a sample taken mid-animation decides nothing")
        state.poll(
            screens: [screen], reservations: [1: 60], windows: [12: partway],
            mouseDownAt: CGPoint(x: 400, y: 1050), now: start + .seconds(2))
        precondition(state.records[12] == nil, "unless the pointer is what is resizing it")
        state.poll(
            screens: [screen], reservations: [:], windows: [10: short, 11: partway], now: start + .seconds(3))
        precondition(state.canRestore(10, live: short), "the finished animation is still repaired")
        state.poll(screens: [screen], reservations: [:], windows: [11: partway], now: start + .seconds(4))
        precondition(state.records[11] == nil, "and a resize that never reached the line is the reader's own")
    }
}
