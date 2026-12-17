import SwiftUI

@MainActor
@Observable
final class ClipboardEditState {
    var text: String

    init(_ text: String) { self.text = text }

    var canSave: Bool {
        text.count <= ClipboardStore.maxTextLength
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !text.utf8.contains(0)
    }
}

struct ClipboardEditField: NSViewRepresentable {
    let draft: ClipboardEditState

    func makeCoordinator() -> Coordinator { Coordinator(draft) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        guard let editor = scroll.documentView as? NSTextView else { return scroll }
        editor.isRichText = false
        editor.importsGraphics = false
        editor.drawsBackground = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.textContainerInset = NSSize(width: 6, height: 9)
        editor.font = .systemFont(ofSize: NSFont.systemFontSize)
        editor.string = draft.text
        editor.setAccessibilityLabel("Clipboard entry")
        editor.delegate = context.coordinator
        DispatchQueue.main.async { [weak editor] in
            guard let editor, let window = editor.window, window.isKeyWindow else { return }
            window.makeFirstResponder(editor)
        }
        return scroll
    }

    // The editor owns the insertion point, marked text, and undo stack throughout the dialog.
    func updateNSView(_ view: NSScrollView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let draft: ClipboardEditState
        init(_ draft: ClipboardEditState) { self.draft = draft }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            draft.text = editor.string
        }
    }
}
