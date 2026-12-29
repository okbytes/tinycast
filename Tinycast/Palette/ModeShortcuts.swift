import SwiftUI

extension View {
    /// The other screens, one click from the bar; a pointer brings them, so at rest it stays bare.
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
            if hovered, !modes.isEmpty { buttons }
        }
        .contentShape(Rectangle())
        .armedHover($hovered)
    }

    private var buttons: some View {
        HStack(spacing: Theme.Spacing.xs) {
            ForEach(Array(modes.enumerated()), id: \.element) { index, mode in
                ModeButton(mode: mode, delay: Double(index) * Theme.Motion.stagger) { open(mode) }
            }
        }
        .padding(.trailing, (Theme.Size.compactHeight - Theme.Size.modeButton) / 2)
    }
}

private struct ModeButton: View {
    let mode: PaletteMode
    let delay: TimeInterval
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrived = false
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
        .opacity(arrived ? 1 : 0)
        .offset(x: arrived ? 0 : Theme.Spacing.xl)
        .onAppear {
            let reveal = Animation.snappy(duration: Theme.Duration.enter).delay(delay)
            withAnimation(reduceMotion ? nil : reveal) { arrived = true }
        }
        .help(mode.title)
        .accessibilityLabel(mode.title)
    }
}
