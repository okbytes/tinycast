import SwiftUI

/// The message pill, led by its tone's mark or a spinner. See docs/ui.md#dialogs--hud.
struct MessageHUDView: View {
    enum Accessory {
        case tone(DialogTone)
        case progress
    }

    let message: String
    let accessory: Accessory

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            mark
            Text(message)
                .font(Theme.Typography.bar)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
        }
        .padding(.leading, Theme.Spacing.xl)
        .padding(.trailing, Theme.Spacing.hudTrailing)
        .frame(maxWidth: Theme.Size.hudMaxWidth, alignment: .leading)
        .fixedSize()
        .frame(height: Theme.Size.hudHeight)
        .glassSurface(cornerRadius: Theme.Size.hudHeight / 2)
    }

    /// One box for both marks, so swapping a spinner for its outcome cannot resize the pill.
    private var mark: some View {
        symbol
            .font(Theme.Typography.menuIcon)
            .frame(width: Theme.Size.menuIcon, height: Theme.Size.menuIcon)
    }

    @ViewBuilder
    private var symbol: some View {
        switch accessory {
        case .tone(let tone):
            Image(systemName: tone.hudSymbol)
                .foregroundStyle(tone.tint)
        case .progress:
            // A `ProgressView` spinner is drawn by AppKit and ignores every tint it is given.
            Image(systemName: "progress.indicator")
                .foregroundStyle(Theme.Colors.progress)
                .symbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing)
        }
    }
}

/// File-scoped on purpose, so nothing can reach for it when building a dialog.
extension DialogTone {
    fileprivate var hudSymbol: String {
        switch self {
        case .neutral: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .danger: return "exclamationmark.triangle.fill"
        }
    }
}
