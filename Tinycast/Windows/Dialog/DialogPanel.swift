import AppKit
import Carbon.HIToolbox

/// One dialog's panel; keys go through `sendEvent`, so Esc/↵ need no focused subview.
final class DialogPanel: NSPanel {
    enum Key {
        case cancel
        case confirm
    }

    var onKey: ((Key) -> Void)?
    var editsText = false

    init(content: NSView, cornerRadius: CGFloat) {
        super.init(
            contentRect: NSRect(origin: .zero, size: content.frame.size),
            styleMask: [.borderless, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .dialog
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isMovableByWindowBackground = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        // Suppresses AppKit's own window animation; `fadeIn`/`fadeOut` replace it.
        animationBehavior = .none
        isReleasedWhenClosed = false
        content.wantsLayer = true
        content.layer?.cornerRadius = cornerRadius
        content.layer?.cornerCurve = .continuous
        content.layer?.masksToBounds = true
        contentView = content
    }

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown, let onKey else {
            super.sendEvent(event)
            return
        }
        if editsText, let editor = firstResponder as? NSTextView {
            if editor.hasMarkedText() {
                super.sendEvent(event)
                return
            }
            if Self.editCommand(event, in: editor) { return }
        }
        switch Int(event.keyCode) {
        case kVK_Escape:
            onKey(.cancel)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            if !editsText || event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command {
                onKey(.confirm)
            } else {
                super.sendEvent(event)
            }
        default:
            super.sendEvent(event)
        }
    }

    // The accessory app has no standard Edit menu to own these key equivalents.
    private static func editCommand(_ event: NSEvent, in editor: NSTextView) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard flags == .command || flags == [.command, .shift] else { return false }
        let key = ASCIIKeyboardLayout.character(for: event)?.lowercased()
            ?? event.charactersIgnoringModifiers?.lowercased()
        if flags.contains(.shift) {
            guard key == "z" else { return false }
            editor.undoManager?.redo()
            return true
        }
        switch key {
        case "a": editor.selectAll(nil)
        case "c": editor.copy(nil)
        case "v": editor.pasteAsPlainText(nil)
        case "x": editor.cut(nil)
        case "z": editor.undoManager?.undo()
        default: return false
        }
        return true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
