import SwiftUI

extension View {
    /// Lays content out once at full height and lets only the glass around it grow from the bar.
    func palettePanel(collapsed: Bool) -> some View {
        modifier(PaletteGrowth(collapsed: collapsed))
    }
}

/// Its own modifier so visibility is read here: a summon must not re-render the palette's body.
private struct PaletteGrowth: ViewModifier {
    @Environment(PaletteState.self) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let collapsed: Bool

    func body(content: Content) -> some View {
        content
            .frame(height: Theme.Size.panelHeight, alignment: .top)
            // Rows are readable from their first frame; only the glass's edge travels.
            .transaction(value: collapsed) { $0.animation = nil }
            .frame(
                height: collapsed ? Theme.Size.compactHeight : Theme.Size.panelHeight,
                alignment: .top
            )
            .glassSurface(cornerRadius: Theme.Radius.panel)
            .animation(growth, value: collapsed)
            // Without a floor, content taller than the not-yet-resized window would be centred.
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
    }

    /// Only a change made in front of the user moves; a hidden palette arrives already sized.
    private var growth: Animation? {
        palette.isVisible && !reduceMotion ? Theme.Motion.growth : nil
    }
}
