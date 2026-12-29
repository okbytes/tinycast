import CoreGraphics
import Foundation

/// Pure geometry, entirely in AX space. See docs/features/window-management.md#coordinate-space.
enum WindowPlacementEngine {
    /// A display, already converted to AX space by the caller.
    struct Screen: Equatable, Sendable {
        /// `CGDirectDisplayID` in the app; any stable value in tests.
        let id: Int
        let frame: CGRect
        /// Everything below the menu bar; the Dock is deliberately not subtracted.
        let usableFrame: CGRect
    }

    /// Where a window that refused to shrink sits in its slot; a left half stays left-aligned.
    struct Anchor: Equatable, Sendable {
        /// `min` is left / top, since +Y points down here.
        enum Axis: Equatable, Sendable { case min, center, max }

        var horizontal: Axis
        var vertical: Axis

        static let topLeading = Anchor(horizontal: .min, vertical: .min)

        /// Places `size` inside `slot` per the anchor, when an app clamped itself larger.
        func place(_ size: CGSize, in slot: CGRect) -> CGRect {
            func origin(
                _ axis: Axis, slotMin: CGFloat, slotLength: CGFloat, length: CGFloat
            )
                -> CGFloat
            {
                switch axis {
                case .min: return slotMin
                case .center: return slotMin + (slotLength - length) / 2
                case .max: return slotMin + slotLength - length
                }
            }
            return CGRect(
                x: origin(
                    horizontal, slotMin: slot.minX, slotLength: slot.width, length: size.width),
                y: origin(vertical, slotMin: slot.minY, slotLength: slot.height, length: size.height),
                width: size.width, height: size.height)
        }
    }

    /// The three commands the user tunes in Settings; `standard` is also every setting's default.
    struct Preferences: Equatable, Sendable {
        var halfStart: WindowCommand.HalfSide
        var quarterStart: WindowCommand.QuarterCorner
        /// Center's width, as a percentage of the display.
        var centerWidth: Int

        static let standard = Preferences(halfStart: .left, quarterStart: .topLeft, centerWidth: 75)
    }

    /// The widths Center offers, in percent; the file is held to the same range.
    static let centerWidthRange = 20...100

    struct Input: Equatable, Sendable {
        var command: WindowCommand.ID
        var windowFrame: CGRect
        var screens: [Screen]
        /// The slot in the command's cycle, chosen by the mover so the geometry stays stateless.
        var step: Int
        /// Center's width, as a percentage of the display.
        var centerWidth: Int

        init(
            command: WindowCommand.ID, windowFrame: CGRect, screens: [Screen], step: Int = 0,
            centerWidth: Int = Preferences.standard.centerWidth
        ) {
            self.command = command
            self.windowFrame = windowFrame
            self.screens = screens
            self.step = step
            self.centerWidth = centerWidth
        }
    }

    struct Placement: Equatable, Sendable {
        var frame: CGRect
        var screenID: Int
        var anchor: Anchor
        var resizes: Bool
    }

    // MARK: - Entry point

    /// The target placement, or `nil` when the mover should write nothing at all.
    static func placement(for input: Input) -> Placement? {
        guard let host = screen(containing: input.windowFrame, in: input.screens),
            host.usableFrame.width > 0, host.usableFrame.height > 0
        else { return nil }

        // `cycleLength` is 1 for a non-cycling command, so a stale step can never leak in.
        let step = wrapped(input.step, into: WindowCommandCatalog.cycleLength(for: input.command))
        let canvas = canvas(host.usableFrame)
        let current = input.windowFrame

        switch input.command {
        case .half:
            return tilePlacement(WindowCommand.HalfSide.cycle[step].fractions, on: host)

        case .quarter:
            return tilePlacement(WindowCommand.QuarterCorner.cycle[step].fractions, on: host)

        case .maximize:
            return Placement(
                frame: canvas, screenID: host.id, anchor: .topLeading, resizes: true)

        // A window that can't take this size sits centred on both axes, not pinned to the top.
        case .center:
            let width = CGFloat(clampedCenterWidth(input.centerWidth)) / 100
            return tilePlacement(
                Fractions(
                    x0: (1 - width) / 2, x1: (1 + width) / 2, y0: 0, y1: 1,
                    anchor: Anchor(horizontal: .center, vertical: .center)),
                on: host)

        case .moveLeft, .moveRight, .moveUp, .moveDown:
            return Placement(
                frame: pushed(current, in: canvas, command: input.command), screenID: host.id,
                anchor: .topLeading, resizes: false)
        }
    }

    /// The slot a press that starts a new chain lands on: the starting position Settings names.
    static func firstStep(for command: WindowCommand.ID, preferences: Preferences) -> Int {
        switch command {
        case .half: return WindowCommand.HalfSide.cycle.firstIndex(of: preferences.halfStart) ?? 0
        case .quarter:
            return WindowCommand.QuarterCorner.cycle.firstIndex(of: preferences.quarterStart) ?? 0
        case .maximize, .center, .moveLeft, .moveRight, .moveUp, .moveDown: return 0
        }
    }

    // MARK: - Screens

    /// The display a window lives on: most overlapping area wins, else the one holding its centre.
    static func screen(containing frame: CGRect, in screens: [Screen]) -> Screen? {
        guard !screens.isEmpty else { return nil }
        var best: (screen: Screen, area: CGFloat)?
        for screen in screens {
            let overlap = screen.frame.intersection(frame)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > (best?.area ?? 0) { best = (screen, area) }
        }
        if let best, best.area > 0 { return best.screen }
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        return screens.first { $0.frame.contains(centre) } ?? screens.first
    }

    // MARK: - Tiles

    fileprivate struct Fractions {
        var x0: CGFloat
        var x1: CGFloat
        var y0: CGFloat
        var y1: CGFloat
        var anchor: Anchor
    }

    private static func tilePlacement(_ fractions: Fractions, on screen: Screen) -> Placement {
        let frame = tile(
            screen.usableFrame, x0: fractions.x0, x1: fractions.x1, y0: fractions.y0,
            y1: fractions.y1)
        return Placement(
            frame: frame, screenID: screen.id, anchor: fractions.anchor, resizes: true)
    }

    /// A tile from fractional bounds of `visible`. See docs/features/window-management.md#geometry.
    static func tile(
        _ visible: CGRect, x0: CGFloat, x1: CGFloat, y0: CGFloat, y1: CGFloat
    ) -> CGRect {
        let left = visible.minX + x0 * visible.width
        let right = visible.minX + x1 * visible.width
        let top = visible.minY + y0 * visible.height
        let bottom = visible.minY + y1 * visible.height
        return rounded(
            CGRect(
                x: left, y: top, width: max(1, right - left), height: max(1, bottom - top)))
    }

    /// The box free-floating commands work in.
    static func canvas(_ visible: CGRect) -> CGRect {
        rounded(visible)
    }

    /// settings.json and backups refuse a width outside the range; this catches a defaults write.
    static func clampedCenterWidth(_ percent: Int) -> Int {
        min(max(percent, centerWidthRange.lowerBound), centerWidthRange.upperBound)
    }

    // MARK: - Moves

    /// Flush against one canvas edge; the size and the other axis's position stay put.
    private static func pushed(
        _ frame: CGRect, in canvas: CGRect, command: WindowCommand.ID
    )
        -> CGRect
    {
        var moved = frame
        switch command {
        case .moveLeft: moved.origin.x = canvas.minX
        case .moveRight: moved.origin.x = canvas.maxX - frame.width
        case .moveUp: moved.origin.y = canvas.minY
        case .moveDown: moved.origin.y = canvas.maxY - frame.height
        default: break
        }
        return rounded(clamped(moved, into: canvas))
    }

    // MARK: - Frame writes

    static let tolerance: CGFloat = 2
    enum Setter: Sendable { case size, position }
    static let fallback: [Setter] = [.size, .position, .size]

    static func writePlan(from source: CGRect?, to target: CGRect, canvas: CGRect?) -> [Setter] {
        guard let source else { return fallback }
        // The tolerance judges landings; applied to a size write, it leaves a seam between tiles.
        let resizes = source.size != target.size
        if !resizes, !originDrifted(source, from: target) { return [] }
        guard let canvas, canvas.contains(CGPoint(x: source.midX, y: source.midY)),
            canvas.contains(target)
        else { return fallback }

        let width = target.width - source.width
        let height = target.height - source.height
        let move = source.origin != target.origin
        if !resizes { return [.position] }
        if width >= 0, height >= 0,
            canvas.contains(CGRect(origin: target.origin, size: source.size))
        {
            return move ? [.position, .size] : [.size]
        }
        if width <= 0, height <= 0,
            canvas.contains(CGRect(origin: source.origin, size: target.size))
        {
            return move ? [.size, .position] : [.size]
        }
        return fallback
    }

    static func originDrifted(_ actual: CGRect, from target: CGRect) -> Bool {
        abs(actual.minX - target.minX) > tolerance || abs(actual.minY - target.minY) > tolerance
    }

    static func correctedFrame(
        for actual: CGRect, target: CGRect, anchor: Anchor, canvas: CGRect?, dockFit: Bool
    ) -> CGRect {
        var slot = anchor.place(actual.size, in: target)
        if let canvas { slot = clamped(slot, into: canvas) }
        slot = rounded(slot)
        if dockFit { slot.origin.y = actual.minY }
        return slot
    }

    // MARK: - Held frames

    struct DockLine: Equatable, Sendable {
        let bottom: CGFloat
        let y: CGFloat

        init(screen: Screen, inset: CGFloat) {
            bottom = screen.frame.maxY
            y = bottom - inset
        }

        func matches(before: CGRect, after: CGRect, tolerance: CGFloat) -> Bool {
            before.maxY <= bottom + tolerance && before.maxY - y > tolerance
                && abs(after.maxY - y) <= tolerance
        }
    }

    /// Where windows stop above a Dock that is always shown; empty when it takes no bottom space.
    static func pinnedLines(on screen: Screen, inset: CGFloat) -> [DockLine] {
        inset > tolerance ? [DockLine(screen: screen, inset: inset)] : []
    }

    /// What happened to a frame we placed since we placed it.
    enum HeldFrameChange: Equatable, Sendable {
        case unchanged
        case dockShrink
        case other
    }

    /// A Dock at its largest tile size plus its padding; a deeper lift is not the Dock's doing.
    static let dockReserveLimit: CGFloat = 160
    /// Margin around a window's edge or frame where a held mouse button reads as a user drag.
    static let dragEdgeMargin: CGFloat = 16

    static func heldFrameChange(
        from held: CGRect, to current: CGRect, lines: [DockLine], tolerance: CGFloat
    ) -> HeldFrameChange {
        guard keepsHorizontal(held, current, tolerance: tolerance) else { return .other }
        let lift = held.maxY - current.maxY
        let topShift = held.minY - current.minY
        if abs(lift) <= tolerance && abs(topShift) <= tolerance { return .unchanged }
        guard lift > tolerance, lift <= dockReserveLimit,
            lines.contains(where: { $0.matches(before: held, after: current, tolerance: tolerance) })
        else { return .other }
        // Full-height windows shrink from the bottom; shorter bottom-edge windows shift up.
        return topShift >= -tolerance && topShift <= lift + tolerance ? .dockShrink : .other
    }

    private static func keepsHorizontal(_ held: CGRect, _ current: CGRect, tolerance: CGFloat) -> Bool {
        abs(current.minX - held.minX) <= tolerance && abs(current.width - held.width) <= tolerance
    }

    /// An animated Dock fit caught part-way: rising toward `line`, but not there yet.
    static func isRising(
        from held: CGRect, to current: CGRect, toward line: DockLine, tolerance: CGFloat
    ) -> Bool {
        let lift = held.maxY - current.maxY
        let topShift = held.minY - current.minY
        return keepsHorizontal(held, current, tolerance: tolerance)
            && held.maxY <= line.bottom + tolerance && lift > tolerance
            && current.maxY > line.y + tolerance
            && topShift >= -tolerance && topShift <= lift + tolerance
    }

    /// True when a held mouse button sits on `current`, rather than on the Dock or another window.
    static func isPointerOnWindow(_ pointer: CGPoint, frame current: CGRect) -> Bool {
        current.insetBy(dx: -dragEdgeMargin, dy: -dragEdgeMargin).contains(pointer)
    }

    /// Un-clamped frame to hold when a placement landed short of the bottom under a reservation.
    static func clampedHoldFrame(
        asked: CGRect, applied: CGRect, anchor: Anchor, canResize: Bool, lines: [DockLine],
        tolerance: CGFloat
    ) -> CGRect? {
        let vertical = canResize ? asked : anchor.place(applied.size, in: asked)
        let expected = CGRect(
            x: applied.minX, y: vertical.minY, width: applied.width, height: vertical.height)
        return heldFrameChange(from: expected, to: applied, lines: lines, tolerance: tolerance) == .dockShrink
            ? expected : nil
    }

    /// True when `frame`'s bottom edge reaches into the display's bottom Dock band.
    static func touchesBottomDockZone(_ frame: CGRect, on screen: Screen) -> Bool {
        (-tolerance...dockReserveLimit).contains(screen.frame.maxY - frame.maxY)
    }

    // MARK: - Primitives

    /// Rounds the four edges, so two tiles sharing a boundary round it identically.
    static func rounded(_ rect: CGRect) -> CGRect {
        let minX = rect.minX.rounded()
        let minY = rect.minY.rounded()
        let maxX = rect.maxX.rounded()
        let maxY = rect.maxY.rounded()
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    /// Keeps `frame` inside `box` unresized; an oversized window pins its leading edge.
    static func clamped(_ frame: CGRect, into box: CGRect) -> CGRect {
        let x = min(max(frame.minX, box.minX), max(box.minX, box.maxX - frame.width))
        let y = min(max(frame.minY, box.minY), max(box.minY, box.maxY - frame.height))
        return CGRect(x: x, y: y, width: frame.width, height: frame.height)
    }

    /// Wraps into `0..<length`, so neither a negative nor an overrun step escapes the cycle.
    private static func wrapped(_ value: Int, into length: Int) -> Int {
        ((value % length) + length) % length
    }
}

extension CGRect {
    /// Every edge within `tolerance`: what "the window is still where it was" means here.
    func approximatelyEquals(_ other: CGRect, tolerance: CGFloat) -> Bool {
        abs(minX - other.minX) <= tolerance && abs(minY - other.minY) <= tolerance
            && abs(width - other.width) <= tolerance && abs(height - other.height) <= tolerance
    }
}

extension WindowCommand.HalfSide {
    fileprivate var fractions: WindowPlacementEngine.Fractions {
        switch self {
        case .left:
            WindowPlacementEngine.Fractions(x0: 0, x1: 0.5, y0: 0, y1: 1, anchor: .topLeading)
        case .right:
            WindowPlacementEngine.Fractions(
                x0: 0.5, x1: 1, y0: 0, y1: 1,
                anchor: WindowPlacementEngine.Anchor(horizontal: .max, vertical: .min))
        }
    }
}

extension WindowCommand.QuarterCorner {
    fileprivate var fractions: WindowPlacementEngine.Fractions {
        typealias Anchor = WindowPlacementEngine.Anchor
        return switch self {
        case .topLeft:
            WindowPlacementEngine.Fractions(x0: 0, x1: 0.5, y0: 0, y1: 0.5, anchor: .topLeading)
        case .topRight:
            WindowPlacementEngine.Fractions(
                x0: 0.5, x1: 1, y0: 0, y1: 0.5, anchor: Anchor(horizontal: .max, vertical: .min))
        case .bottomLeft:
            WindowPlacementEngine.Fractions(
                x0: 0, x1: 0.5, y0: 0.5, y1: 1, anchor: Anchor(horizontal: .min, vertical: .max))
        case .bottomRight:
            WindowPlacementEngine.Fractions(
                x0: 0.5, x1: 1, y0: 0.5, y1: 1, anchor: Anchor(horizontal: .max, vertical: .max))
        }
    }
}

extension WindowPlacementEngine {
    struct DockPreferences: Equatable, Sendable {
        var autohide: Bool?
        var orientation: String?
        var tileSize: Int?
        var magnification: Bool?

        var allowsBottomEpisode: Bool {
            autohide != false && orientation != "left" && orientation != "right"
        }

        func reservesBottom(_ inset: CGFloat) -> Bool {
            allowsBottomEpisode && inset > tolerance
        }
    }

    enum DockSurface: String { case backdrop, strip, other }

    static func dockSurface(_ bounds: CGRect, layer: Int, on screen: CGRect) -> DockSurface {
        let overlap = bounds.intersection(screen)
        guard !overlap.isEmpty else { return .other }
        if layer == 20, bounds.width > 200, bounds.height > 200 { return .backdrop }
        guard bounds.height <= 200, overlap.width > max(50, bounds.height),
            abs(overlap.maxY - screen.maxY) <= tolerance
        else { return .other }
        return .strip
    }

    struct DockRecovery {
        struct Window: Equatable, Sendable {
            var pid: pid_t
            let displayID: Int
            var frame: CGRect
        }

        struct Record {
            let before: Window
            let held: Bool
            var shortened = false
            var attempts: [ContinuousClock.Instant] = []
        }

        private struct Episode {
            var lines: [DockLine] = []
            var clearedAt: ContinuousClock.Instant?
        }

        private(set) var screens: [Screen] = []
        private var normal: [CGWindowID: Window] = [:]
        private var sampledAt: ContinuousClock.Instant?
        private var episodes: [Int: Episode] = [:]
        private(set) var activeReservations: [Int: CGFloat] = [:]
        private(set) var records: [CGWindowID: Record] = [:]
        private static let freshness = Duration.seconds(3)
        private static let passiveExpiry = Duration.seconds(600)
        private static let capacity = 128

        static func uniqueID(in windows: [CGWindowID: Window], pid: pid_t, frame: CGRect) -> CGWindowID? {
            var match: CGWindowID?
            for (id, window) in windows where window.pid == pid {
                guard window.frame.approximatelyEquals(frame, tolerance: tolerance) else { continue }
                guard match == nil else { return nil }
                match = id
            }
            return match
        }

        mutating func didPlace(id: CGWindowID?, hold: Window?, clamped: Bool = false) {
            guard let id else { return }
            release(id)
            if let hold { records[id] = Record(before: hold, held: true, shortened: clamped) }
        }

        mutating func release(_ id: CGWindowID) {
            normal[id] = nil
            records[id] = nil
        }

        mutating func release(pid: pid_t) {
            records = records.filter { $0.value.before.pid != pid }
            normal = normal.filter { $0.value.pid != pid }
        }

        mutating func forgetBaseline() {
            normal.removeAll()
            sampledAt = nil
        }

        func lines(on display: Int) -> [DockLine] {
            episodes[display]?.lines ?? []
        }

        @discardableResult
        mutating func poll(
            screens current: [Screen], reservations: [Int: CGFloat], windows: [CGWindowID: Window]?,
            mouseDownAt pointer: CGPoint? = nil, now: ContinuousClock.Instant
        ) -> Set<Int> {
            invalidateChangedDisplays(current)
            let ended = Set(activeReservations.keys).subtracting(reservations.keys)
            let began = Set(reservations.keys).subtracting(activeReservations.keys)
            expire(at: now, restarting: began)
            for screen in screens {
                guard let inset = reservations[screen.id] else { continue }
                let line = DockLine(screen: screen, inset: inset)
                var episode = episodes[screen.id] ?? Episode()
                if !episode.lines.contains(line) {
                    if episode.lines.count == 16 { episode.lines.removeFirst() }
                    episode.lines.append(line)
                }
                episodes[screen.id] = episode
            }

            // Freeze the good frame before the first constrained sample can replace it.
            if let sampledAt, now - sampledAt <= Self.freshness {
                seed(normal, on: began)
            }
            if let windows {
                seed(windows, on: began)
                for (id, record) in records {
                    guard let live = windows[id] else { continue }
                    let cleared = episodes[live.displayID]?.clearedAt
                    let stale = cleared.map { now - $0 > Self.freshness } ?? false
                    let dragged = pointer.map { isPointerOnWindow($0, frame: live.frame) } ?? false
                    switch change(record, live: live, ignoreLine: stale && !record.shortened) {
                    case .other:
                        if dragged || !isSettling(record, live: live) { release(id) }
                    case .unchanged:
                        records[id]?.shortened = false
                    case .dockShrink:
                        if dragged {
                            release(id)
                        } else {
                            records[id]?.shortened = true
                        }
                    }
                }
                normal.removeAll(keepingCapacity: true)
                for (id, window) in windows where reservations[window.displayID] == nil && records[id] == nil {
                    if normal.count == Self.capacity { break }
                    normal[id] = window
                }
                sampledAt = now
            }

            // The last refit can arrive in the very sample that clears the reservation.
            for display in ended { episodes[display]?.clearedAt = now }
            activeReservations = reservations
            return ended
        }

        private mutating func invalidateChangedDisplays(_ current: [Screen]) {
            guard current != screens else { return }
            let changed = Set(screens.compactMap { old in
                current.contains { $0.id == old.id && $0.frame == old.frame } ? nil : old.id
            })
            screens = current
            for display in changed {
                episodes[display] = nil
                activeReservations[display] = nil
            }
            records = records.filter { !changed.contains($0.value.before.displayID) }
            normal = normal.filter { !changed.contains($0.value.displayID) }
        }

        private mutating func expire(at now: ContinuousClock.Instant, restarting: Set<Int>) {
            for (display, episode) in episodes {
                guard let cleared = episode.clearedAt else { continue }
                let discard = restarting.contains(display) || now - cleared > Self.passiveExpiry
                if discard { episodes[display] = nil }
                for (id, record) in records where record.before.displayID == display {
                    let pending = record.shortened || record.held
                    let stale = !pending && now - cleared > Self.freshness
                    if stale || (discard && (!record.held || record.shortened)) { release(id) }
                }
            }
        }

        private mutating func seed(_ windows: [CGWindowID: Window], on displays: Set<Int>) {
            guard !displays.isEmpty else { return }
            for (id, window) in windows where displays.contains(window.displayID) {
                guard records.count < Self.capacity, records[id] == nil,
                    let host = screens.first(where: { $0.id == window.displayID }),
                    touchesBottomDockZone(window.frame, on: host),
                    let line = episodes[host.id]?.lines.last, window.frame.maxY > line.y + tolerance
                else { continue }
                records[id] = Record(before: window, held: false)
            }
        }

        private func change(_ record: Record, live: Window, ignoreLine: Bool = false) -> HeldFrameChange {
            let before = record.before
            guard before.pid == live.pid, before.displayID == live.displayID else { return .other }
            return heldFrameChange(
                from: before.frame, to: live.frame, lines: ignoreLine ? [] : lines(on: live.displayID),
                tolerance: tolerance)
        }

        /// Undecided rather than changed, while the Dock still holds the space being fitted to.
        private func isSettling(_ record: Record, live: Window) -> Bool {
            let before = record.before
            guard before.pid == live.pid, before.displayID == live.displayID,
                let episode = episodes[live.displayID], episode.clearedAt == nil,
                let line = episode.lines.last
            else { return false }
            return isRising(from: before.frame, to: live.frame, toward: line, tolerance: tolerance)
        }

        func canRestore(_ id: CGWindowID, live: Window?) -> Bool {
            guard let live, let record = records[id], record.shortened,
                activeReservations[live.displayID] == nil
            else { return false }
            return change(record, live: live) == .dockShrink
        }

        mutating func beginAttempt(_ id: CGWindowID, mouseDown: Bool, now: ContinuousClock.Instant) -> Bool {
            guard !mouseDown, var record = records[id], record.shortened,
                activeReservations[record.before.displayID] == nil
            else { return false }
            record.attempts.removeAll { now - $0 > .seconds(10) }
            guard record.attempts.count < 2 else { return false }
            record.attempts.append(now)
            records[id] = record
            return true
        }
    }
}
