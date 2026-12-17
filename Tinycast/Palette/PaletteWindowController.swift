import AppKit
import Carbon.HIToolbox
import QuickLookUI
import SwiftUI

@MainActor
final class PaletteWindowController: NSObject, NSWindowDelegate {
    private unowned let core: AppCore
    private var panel: PalettePanel?
    let quickLook = PaletteQuickLookController()
    private(set) var previousApp: NSRunningApplication?
    /// Our key window at summon time, so hiding hands focus back to Settings, not a stale app.
    private(set) weak var previousOwnWindow: NSWindow?
    private weak var previousEditor: NSTextView?
    private var pasteApp: NSRunningApplication?
    private var popToRootTimer: Timer?
    // Reopen beat the timeout, so select the preserved query.
    private var queryWasPreserved = false
    /// Set by a pop to root while hidden and spent by the next show: that screen is already fresh.
    private(set) var isPoppedToRoot = false
    /// Resolved once per show; the top edge is the one that must not drift.
    private var anchor: CGPoint?
    /// ⌘⎋: the window server claims it, so no keystroke is left for the responder chain to see.
    private lazy var commandEscapeTap = CommandEscapeTap { [weak self] in
        guard let self, self.panel?.isKeyWindow == true else { return }
        self.core.palette.prepare(mode: .launcher)
    }

    init(core: AppCore) {
        self.core = core
        super.init()
        quickLook.onKeyLost = { [weak core] in
            core?.paletteCoordinator.hidePalette(restoreFocus: false)
        }
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func show() {
        Signposts.interval("PaletteWindowController.show") {
            isPoppedToRoot = false
            core.palette.focusToken = UUID()
            // Summoned over one of our own windows: there is no external paste or focus target.
            let frontmost = NSWorkspace.shared.frontmostApplication
            let ownPID = NSRunningApplication.current.processIdentifier
            // Recorded even when another app is frontmost: our panels take key without activating.
            let key = NSApp.keyWindow
            // A mode switch re-shows the palette while it holds key; keep what it recorded then.
            if panel == nil || key !== panel {
                previousOwnWindow = key
                previousEditor = key?.firstResponder as? NSTextView
                previousApp = frontmost?.processIdentifier == ownPID ? nil : frontmost
                pasteApp = key == nil ? previousApp : nil
            }
            core.palette.pasteTarget = PasteTarget(app: pasteApp)
            let panel = ensurePanel()
            // Undo a sink a modal left behind, unless one is still up.
            if NSApp.modalWindow == nil { panel.level = .palette }
            // Open disarmed: a pointer already over a row must not highlight it.
            core.palette.disarmHoverHighlight(pointerAt: NSEvent.mouseLocation)
            // Re-resolve the anchor now, then hold it so resizes never move the window.
            anchor = nil
            // Size and place before ordering front, so a compact summon never flashes.
            positionPanel(panel, collapsed: core.paletteCoordinator.paletteIsCollapsed)
            // Flush first-mount layout off-screen, so the safe-area settle isn't visible.
            panel.contentView?.layoutSubtreeIfNeeded()
            core.inputSourceSwitcher.beginSession(
                preferredInputSourceID: core.settings.autoSwitchInputSourceID)
            core.palette.noteVisible(true)
            core.clipboardStore.setTextSearchActive(true)
            // Non-activating, so summoning never raises our own aux windows behind it.
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
            // A never-activated login item can drop the first key request, so re-assert.
            DispatchQueue.main.async { [weak panel] in
                guard let panel, panel.isVisible, !panel.isKeyWindow else { return }
                panel.makeKeyAndOrderFront(nil)
            }
        }
    }

    /// The character a bare-⌘ chord names, through the ASCII layout so an IME cannot move it.
    private static func commandCharacter(from event: NSEvent) -> String? {
        guard !event.isARepeat,
            event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command
        else { return nil }
        return ASCIIKeyboardLayout.character(for: event)?.lowercased()
            ?? event.charactersIgnoringModifiers?.lowercased()
    }

    /// Shift is allowed, since ⌘+ is a shifted = on most layouts; the base key decides.
    private static func emojiGridZoom(from event: NSEvent) -> EmojiGridZoom? {
        guard !event.isARepeat, event.modifierFlags.isDisjoint(with: [.option, .control]) else {
            return nil
        }
        switch ASCIIKeyboardLayout.character(for: event) {
        case "0": return .actualSize
        case "=", "+": return .zoomIn
        case "-": return .zoomOut
        default: return nil
        }
    }

    func hide(restoreFocus: Bool) {
        panel?.orderOut(nil)
        quickLook.close()
        commandEscapeTap.disable()
        core.inputSourceSwitcher.endSession()
        core.palette.noteVisible(false)
        core.clipboardStore.setTextSearchActive(false)
        // Drop the anchor, so the next summon re-resolves for the screen in use then.
        anchor = nil
        // Drop the multi-MB preview bitmaps, so idle RAM returns near baseline.
        ImageThumbnail.purgePreviews()
        FilePreviewThumbnail.purgePreviews()
        IconCache.purgeFitted()
        schedulePopToRoot()
        guard restoreFocus else { return }
        // Our own window first: it is still open, and activating another app would bury it.
        if let own = previousOwnWindow, own.isVisible {
            own.makeKeyAndOrderFront(nil)
        } else {
            previousApp?.activate()
        }
    }

    /// Pop to Root Search: reset now, or after the delay unless a reopen consumes it.
    private func schedulePopToRoot() {
        popToRootTimer?.invalidate()
        let timeout = core.settings.popToRootTimeout
        guard timeout != .immediately else {
            popToRoot()
            return
        }
        popToRootTimer = Timer.scheduledTimer(withTimeInterval: timeout.interval, repeats: false) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.popToRootTimer = nil
                self.popToRoot()
            }
        }
    }

    private func popToRoot() {
        core.palette.prepare(mode: .launcher)
        isPoppedToRoot = true
    }

    /// Skip the Pop to Root Search delay, for a close that means to reset as well as hide.
    func popToRootNow() {
        popToRootTimer?.invalidate()
        popToRootTimer = nil
        popToRoot()
    }

    /// True while a hidden palette still holds pre-close state; consuming cancels the reset.
    func consumePreservedState() -> Bool {
        guard let timer = popToRootTimer else { return false }
        timer.invalidate()
        popToRootTimer = nil
        queryWasPreserved = true
        return true
    }

    func pasteClipboard(keepingOpen: Bool = false) {
        let target = pasteApp
        let editor = previousEditor
        let changeCount = NSPasteboard.general.changeCount
        if !keepingOpen { core.paletteCoordinator.hidePalette(restoreFocus: editor != nil) }
        guard NSPasteboard.general.changeCount == changeCount else { return }
        if let editor, editor.isEditable, editor.window?.isVisible == true,
            editor.window?.firstResponder === editor
        {
            editor.paste(nil)
            return
        }
        Paster.pasteContents(
            into: target, delivery: keepingOpen ? .inPlace : .activate
        ) { [weak self] delivered, count in
            guard !delivered, NSPasteboard.general.changeCount == count else { return }
            self?.core.showMessage("Couldn’t paste. The item is on the clipboard.", tone: .danger)
        }
    }

    // MARK: - Quick Look

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel?) -> Bool {
        MainActor.assumeIsolated { quickLook.acceptsControl }
    }

    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel?) {
        guard let panel else { return }
        MainActor.assumeIsolated { quickLook.beginControl(of: panel) }
    }

    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel?) {
        guard let panel else { return }
        MainActor.assumeIsolated {
            quickLook.endControl(of: panel)
            if isVisible { self.panel?.makeKey() }
        }
    }

    // MARK: - NSWindowDelegate

    /// Click-away hides the palette; a dialog or a modal taking key is not a click away.
    func windowDidResignKey(_ notification: Notification) {
        commandEscapeTap.disable()
        guard isVisible, !core.isShowingDialog else { return }
        if quickLook.acceptsControl {
            quickLook.noteKeyLost()
            return
        }
        if core.palette.menuOpen { return }
        // A file panel sets its own level under ours, so sink rather than dismiss.
        if NSApp.modalWindow != nil {
            panel?.level = .normal
            return
        }
        core.paletteCoordinator.hidePalette(restoreFocus: false)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        commandEscapeTap.enable()
        panel?.level = .palette
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // A re-summon leaves first responder where it was, so neither of these gets an event.
            panel?.trackComposition()
            if let context = panel?.fieldEditorContext {
                core.inputSourceSwitcher.applySession(to: context)
            }
            if queryWasPreserved {
                queryWasPreserved = false
                panel?.selectAllFieldEditorText()
            }
        }
    }

    // MARK: - Private

    private func ensurePanel() -> PalettePanel {
        if let panel { return panel }
        let root = RootPaletteView().paletteEnvironment(core)
        let panel = PalettePanel(rootView: root)
        panel.delegate = self
        panel.paletteState = core.palette
        // The switch is scoped to the palette's own editing context, never applied globally.
        panel.onFieldEditorFocused = { [weak self] context in
            self?.core.inputSourceSwitcher.applySession(to: context)
        }
        // Backspace takes Escape's back step but never closes: a root screen falls to the launcher.
        panel.onBareBackspace = { [weak self] in
            guard let core = self?.core, core.palette.query.isEmpty else { return false }
            if core.palette.pop() { return true }
            guard core.palette.mode != .launcher else { return false }
            core.palette.prepare(mode: .launcher)
            return true
        }
        // Handled at the panel: the field editor or a missing main menu eats these first.
        panel.onCommandShortcut = { [weak self] event in
            guard let self else { return false }
            if self.core.palette.mode == .emoji, let zoom = Self.emojiGridZoom(from: event) {
                self.core.palette.noteEmojiGridZoom(zoom)
                return true
            }
            guard let character = Self.commandCharacter(from: event) else { return false }
            if self.core.palette.mode == .clipboard,
                let index = PinSlots.index(forKeyCode: event.keyCode)
            {
                self.core.palette.notePinSlot(index)
                return true
            }
            if self.core.palette.mode == .clipboard, character == "e" || character == "y" {
                self.core.palette.noteClipboardShortcut(character == "e" ? .editEntry : .quickLook)
                return true
            }
            switch character {
            case ",":
                self.core.settingsCoordinator.showSettings()
                return true
            // Pin. Swallowed on every screen, since ⌘. only ever means cancel to a search field.
            case ".":
                self.core.palette.notePinChord()
                return true
            case "w":
                self.core.paletteCoordinator.hidePalette()
                return true
            default:
                return false
            }
        }
        self.panel = panel
        return panel
    }

    /// Resize to the given state, top edge anchored; applied even while hidden.
    func applyCollapsed(_ collapsed: Bool) {
        guard let panel else { return }
        positionPanel(panel, collapsed: collapsed)
    }

    /// Size to height and place against the session anchor, so the list grows downward.
    private func positionPanel(_ panel: NSPanel, collapsed: Bool) {
        guard let anchor = resolveAnchor() else { return }
        let height = collapsed ? Theme.Size.compactHeight : Theme.Size.panelHeight
        let frame = NSRect(
            x: anchor.x, y: anchor.y - height, width: Theme.Size.panelWidth, height: height)
        panel.setFrame(frame, display: true)
    }

    /// Cached until hide, on the cursor's display — never `NSScreen.main`, which follows focus.
    private func resolveAnchor() -> CGPoint? {
        if let anchor { return anchor }
        anchor = NSScreen.underCursor.map {
            PalettePlacement.defaultAnchor(
                in: $0.visibleFrame, width: Theme.Size.panelWidth,
                topMarginFraction: Theme.Size.paletteTopMarginFraction)
        }
        return anchor
    }
}
