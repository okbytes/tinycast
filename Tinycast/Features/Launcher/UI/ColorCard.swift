import SwiftUI

/// The launcher's colour card, built from the calculator card's parts so it reads as one answer.
struct ColorCard: View {
    let color: ColorValue
    let selected: Bool

    /// Wide enough to read as a sample, narrow enough not to read as the card's background.
    private static let swatchWidth: CGFloat = 112

    /// Stated and copied as one notation, so ↵ never yields a colour the card didn't show.
    private var primary: ColorFormat { ColorFormat.primary(for: color) }

    var body: some View {
        LeadCardAnswer(
            caption: AttributedString(primary.title),
            value: AttributedString(primary.string(for: color))
        ) {
            Image(nsImage: IconCache.symbolIcon(named: "paintpalette")).resizable()
        } trailing: {
            // Stretched to the two lines rather than sized: no notation is a fixed height.
            ColorSwatch(color: color, cornerRadius: Theme.Radius.row)
                .frame(width: Self.swatchWidth)
        }
        .fixedSize(horizontal: false, vertical: true)
        .leadCard(selected: selected)
    }
}

/// Actions for the colour card: the header carries the verb, so each row is just its notation.
@MainActor
enum ColorActionsMenu {
    static func content(color: ColorValue, core: AppCore) -> PopoverMenuContent {
        let primary = ColorFormat.primary(for: color)
        return PopoverMenuContent(
            header: "Copy Color as…",
            items: ColorFormat.offered(for: color).map { format in
                PopoverMenuItem(
                    title: format.title, icon: .blank,
                    shortcut: format == primary ? "↵" : nil, detail: format.string(for: color)
                ) {
                    core.clipboardCoordinator.copyColor(color, as: format)
                }
            })
    }
}
