import AppKit

/// The one Cocoa↔AX converter. See docs/features/window-management.md#coordinate-space.
struct AXGeometry {
    let anchorHeight: CGFloat

    /// Snapshot once per command: `NSScreen.screens` can change, and mixing anchors corrupts.
    @MainActor
    init(screens: [NSScreen]) {
        let primary = screens.first { $0.frame.origin == .zero } ?? screens.first
        anchorHeight = primary?.frame.height ?? 0
    }

    /// An involution through `maxY`, never scaled. docs/features/window-management.md
    func flip(_ rect: CGRect) -> CGRect {
        CGRect(
            x: rect.origin.x, y: anchorHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    func flip(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: anchorHeight - point.y)
    }
}

/// Displays, converted into the AX space the geometry layer works in.
@MainActor
enum AXScreens {
    /// Cocoa screens flipped through one snapshotted anchor, never one each.
    static func converted(
        _ screens: [NSScreen], geometry: AXGeometry
    ) -> [WindowPlacementEngine.Screen] {
        screens.enumerated().map { index, screen in
            WindowPlacementEngine.Screen(
                id: screenID(screen, index: index),
                frame: geometry.flip(screen.frame),
                usableFrame: geometry.flip(belowMenuBar(screen)))
        }
    }

    /// Tiles cover the Dock, which never sits on the top edge, so only the menu bar is kept clear.
    private static func belowMenuBar(_ screen: NSScreen) -> CGRect {
        let frame = screen.frame
        return CGRect(
            x: frame.minX, y: frame.minY, width: frame.width,
            height: screen.visibleFrame.maxY - frame.minY)
    }

    /// Space held back on a Dock edge, in points; the menu bar is the top edge and never counts.
    static func dockReservation(of screen: NSScreen) -> CGFloat {
        let frame = screen.frame
        let visible = screen.visibleFrame
        return max(
            0, visible.minY - frame.minY, visible.minX - frame.minX, frame.maxX - visible.maxX)
    }

    /// Space held back on the bottom edge; side Docks change width rather than height.
    static func bottomDockReservation(of screen: NSScreen) -> CGFloat {
        max(0, screen.visibleFrame.minY - screen.frame.minY)
    }

    /// Bottom Dock reservation on the display holding `axFrame`, read live from `NSScreen.screens`.
    static func bottomDockReservation(for axFrame: CGRect) -> CGFloat {
        let screens = NSScreen.screens
        let converted = converted(screens, geometry: AXGeometry(screens: screens))
        guard let host = WindowPlacementEngine.screen(containing: axFrame, in: converted) else {
            return 0
        }
        for (screen, candidate) in zip(screens, converted) where candidate.id == host.id {
            return bottomDockReservation(of: screen)
        }
        return 0
    }

    /// Display ID → bottom Dock reservation in points, only for displays holding bottom space.
    static func bottomDockReservations(
        screens: [NSScreen], converted: [WindowPlacementEngine.Screen]
    ) -> [Int: CGFloat] {
        var result: [Int: CGFloat] = [:]
        for (screen, candidate) in zip(screens, converted) {
            let inset = bottomDockReservation(of: screen)
            if inset > 0 { result[candidate.id] = inset }
        }
        return result
    }

    /// A display without a hardware ID still needs a stable, collision-free ID for this call.
    private static func screenID(_ screen: NSScreen, index: Int) -> Int {
        displayID(screen).map(Int.init) ?? -(index + 1)
    }

    private static func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?
            .uint32Value
    }
}
