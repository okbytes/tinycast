import SwiftUI

extension View {
    /// The one answer every palette list gives to the keyboard and the pointer; selection wins.
    func rowHighlight(
        selected: Bool, hovered: Bool = false, radius: CGFloat = Theme.Radius.row
    ) -> some View {
        background {
            if selected {
                SelectionFill(radius: radius)
            } else if hovered {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.Colors.rowHover)
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension EnvironmentValues {
    /// False while a menu has the keyboard, so only one selection on screen is lit.
    @Entry var selectionHasKeyboard = true
}

private struct SelectionFill: View {
    @Environment(\.selectionHasKeyboard) private var hasKeyboard
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.pixelLength) private var pixel
    let radius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(hasKeyboard ? Theme.Colors.selectionTint : Theme.Colors.selection)
            .strokeBorder(
                contrast == .increased ? Color.primary : Theme.Colors.selectionEdge,
                lineWidth: contrast == .increased ? Theme.Size.hairline : pixel)
    }
}
