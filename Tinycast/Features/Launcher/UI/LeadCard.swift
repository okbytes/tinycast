import SwiftUI

/// Fill and hover for every lead card, so none can answer a selection differently from a row.
private struct LeadCardChrome: ViewModifier {
    let selected: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .rowHighlight(selected: selected, hovered: hovered, radius: Theme.Radius.card)
            .background(
                selected ? .clear : Theme.Colors.cardFill,
                in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .armedHover($hovered)
    }
}

extension View {
    func leadCard(selected: Bool) -> some View {
        modifier(LeadCardChrome(selected: selected))
    }
}

/// An answer to the query itself: what was asked, small, over the answer, large.
struct LeadCardAnswer<Icon: View, Trailing: View>: View {
    let caption: AttributedString
    let value: AttributedString
    @ViewBuilder var icon: Icon
    @ViewBuilder var trailing: Trailing

    var body: some View {
        // The row's own leading metrics, so the answer starts under the query that asked for it.
        HStack(spacing: Theme.Spacing.lg) {
            icon.frame(width: Theme.Size.resultRowIcon, height: Theme.Size.resultRowIcon)
            VStack(alignment: .leading, spacing: Theme.Spacing.xxs) {
                Text(caption)
                    .font(Theme.Typography.rowTrailing)
                    .foregroundStyle(Theme.Colors.textSecondary)
                Text(value)
                    .font(Theme.Typography.answer)
                    .minimumScaleFactor(0.5)
            }
            .lineLimit(1)
            Spacer(minLength: Theme.Spacing.lg)
            trailing
        }
        .padding(.horizontal, Theme.Spacing.md)
        .padding(.vertical, Theme.Spacing.cardInset)
    }
}
