import SwiftUI

extension View {
    /// The other screens, one click from the header; it stays bare until a pointer comes.
    func modeShortcuts(_ modes: [PaletteMode], open: @escaping (PaletteMode) -> Void) -> some View {
        modifier(ModeShortcuts(modes: modes, open: open))
    }
}

/// Hover lives here, so the header underneath never re-renders for the pointer.
private struct ModeShortcuts: ViewModifier {
    let modes: [PaletteMode]
    let open: (PaletteMode) -> Void
    @State private var hovered = false

    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            content
            // Takes its width from the field, so the panel's I-beam stops where the buttons start.
            if hovered, !modes.isEmpty {
                buttons.transition(.opacity.animation(.easeOut(duration: Theme.Duration.hover)))
            }
        }
        .contentShape(Rectangle())
        .armedHover($hovered)
    }

    private var buttons: some View {
        HStack(spacing: Theme.Spacing.xs) {
            ForEach(modes, id: \.self) { mode in
                ModeButton(mode: mode) { open(mode) }
            }
        }
        .padding(.trailing, Theme.Radius.panel - Theme.Size.modeButton / 2)
    }
}

private struct ModeButton: View {
    let mode: PaletteMode
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: SystemSymbolName.outlined(mode.systemImage, isDark: colorScheme == .dark))
                .font(Theme.Typography.modeIcon)
                .foregroundStyle(hovered ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .frame(width: Theme.Size.modeButton, height: Theme.Size.modeButton)
                .background(Circle().fill(hovered ? Theme.Colors.controlHover : Theme.Colors.controlSurface))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: Theme.Duration.hover), value: hovered)
        .help(mode.title)
        .accessibilityLabel(mode.title)
    }
}
