import SwiftUI

/// Owns the field's binding: SwiftUI reads a binding's value when it diffs the field, and that read
/// must register here, not on the shell.
struct SearchField: View {
    @Environment(PaletteState.self) private var vm
    let prompt: String
    let focused: FocusState<Bool>.Binding

    var body: some View {
        @Bindable var vm = vm
        TextField("", text: $vm.query)
            .textFieldStyle(.plain)
            .font(Theme.Typography.searchField)
            .tint(Theme.Colors.textPrimary)
            .focused(focused)
            .frame(maxHeight: .infinity)
            .background(alignment: .leading) { SearchPlaceholder(prompt: prompt) }
            // The prompt used to carry this; without it the field would be unlabelled.
            .accessibilityLabel(Text(prompt))
            // The panel resolves the pointer against this rather than hit-testing for the field.
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: {
                vm.searchFieldFrame = $0
            }
    }
}

/// Reads the query in its own body; the field around it never re-renders for a keystroke.
private struct SearchPlaceholder: View {
    @Environment(PaletteState.self) private var vm
    let prompt: String

    var body: some View {
        // An IME's marked text leaves `query` empty, so the placeholder would overlap it.
        if vm.query.isEmpty, !vm.isComposing {
            Text(prompt)
                .font(Theme.Typography.searchField)
                .foregroundStyle(Theme.Colors.textTertiary)
                .lineLimit(1)
                // Never a click target: tapping the placeholder must still land the caret.
                .allowsHitTesting(false)
        }
    }
}

/// Hover state lives here, so lighting the chevron never re-renders the header around it.
struct HeaderBackButton: View {
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(Theme.Typography.headerIcon)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(hovered ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .frame(width: Theme.Size.resultRowIcon)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: Theme.Duration.hover), value: hovered)
        .help(help)
    }
}
