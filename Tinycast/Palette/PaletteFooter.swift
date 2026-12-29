import SwiftUI

/// The footer control group: primary action and the Actions toggle, bare over the glass.
/// Resolves the screen itself, for the same reason `ScreenContent` does.
struct ActionGroup: View {
    @Environment(PaletteState.self) private var vm
    let resolve: () -> any PaletteScreen
    let tint: Color
    let activate: () -> Void
    let toggleActions: () -> Void

    var body: some View {
        let screen = resolve()
        let count = screen.rows.count
        let selection = count == 0 ? 0 : min(max(vm.selection, 0), count - 1)
        if count > 0, screen.hasPrimaryAction(at: selection) {
            HStack(spacing: Theme.Spacing.xxs) {
                if let caption = screen.caption(at: selection) {
                    Text(caption)
                        .font(Theme.Typography.bar)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .lineLimit(1)
                        .padding(.leading, Theme.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                BarButton(action: activate) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(screen.primaryActionTitle)
                            .font(Theme.Typography.bar)
                            .foregroundStyle(tint)
                        ShortcutHint("↵")
                    }
                }
                BarButton(action: toggleActions) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text("Actions")
                            .font(Theme.Typography.bar)
                            .foregroundStyle(Theme.Colors.textSecondary)
                        ShortcutHint("⌘K")
                    }
                }
            }
        }
    }
}
