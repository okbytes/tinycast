import SwiftUI

/// The message pill, led by its tone's mark. See docs/ui.md#dialogs--hud.
struct MessageHUDView: View {
    let message: String
    let tone: DialogTone

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: tone.hudSymbol)
                .foregroundStyle(tone.tint)
                .font(Theme.Typography.menuIcon)
                .frame(width: Theme.Size.menuIcon, height: Theme.Size.menuIcon)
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
