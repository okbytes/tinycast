import SwiftUI

extension View {
    /// The one material every borderless Tinycast surface is made of. See docs/ui.md#liquid-glass.
    func glassSurface(cornerRadius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return clipShape(shape)
            // Not a glass tint: that drops whenever a menu or dialog takes key from the surface.
            .background(shape.inset(by: Theme.Size.glassRim).fill(Theme.Colors.glassShade))
            // The window owns the shadow, so the glass's own is cut away before the window squares it.
            .background(GlassBackdrop(cornerRadius: cornerRadius).clipShape(shape))
    }
}

/// AppKit's view: `glassEffect` around a text field re-focuses it, which selects what was typed.
private struct GlassBackdrop: NSViewRepresentable {
    let cornerRadius: CGFloat

    func makeNSView(context: Context) -> NSGlassEffectView { NSGlassEffectView() }

    func updateNSView(_ view: NSGlassEffectView, context: Context) {
        view.cornerRadius = cornerRadius
    }
}
