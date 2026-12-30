import AppKit
import Carbon.HIToolbox
import Darwin
import OSLog
import QuickLookUI
import SwiftUI

@MainActor
final class PaletteWindowController: NSObject, NSWindowDelegate {
    private static let logger = Logger(subsystem: "com.tinycast.app", category: "palette")
    private static let memoryReliefDelay = Duration.seconds(5)

    private unowned let core: AppCore
    private var panel: PalettePanel?
    let quickLook = PaletteQuickLookController()
    private(set) var previousApp: NSRunningApplication?
    /// Our key window at summon time, so hiding hands focus back to Settings, not a stale app.
    private(set) weak var previousOwnWindow: NSWindow?
    private weak var previousEditor: NSTextView?
    private var pasteApp: NSRunningApplication?
    private var memoryReliefTask: Task<Void, Never>?
    private var focusGuard = PaletteFocusGuard()
    private var scheduledFocusGeneration: Int?
    private var summonSignpost: OSSignpostIntervalState?
    /// Set by the reset on hiding and spent by the next show: that screen is already fresh.
    private(set) var isFresh = false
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

    /// Builds and lays out the panel off-screen once after launch so the first summon feels instant.
    func prewarm() {
        guard panel == nil else { return }
        let panel = ensurePanel()
        positionPanel(panel)
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    func show() {
        Signposts.interval("PaletteWindowController.show") {
            memoryReliefTask?.cancel()
            memoryReliefTask = nil
            endSummonSignpost()
            summonSignpost = Signposts.begin("Palette.summonToKey")
            isFresh = false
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
            positionPanel(panel)
            // Flush first-mount layout off-screen, so the safe-area settle isn't visible.
            panel.contentView?.layoutSubtreeIfNeeded()
            core.palette.noteVisible(true)
            let generation = focusGuard.noteShow(
                at: ProcessInfo.processInfo.systemUptime, frontmostPID: frontmost?.processIdentifier)
            // Non-activating, so summoning never raises our own aux windows behind it.
            panel.makeKeyAndOrderFront(nil)
            panel.orderFrontRegardless()
            // A never-activated login item can drop the first key request, so verify once next turn.
            DispatchQueue.main.async { [weak self] in
                self?.checkFocus(generation: generation)
            }
        }
    }

    private func checkFocus(generation: Int) {
        guard let panel, !core.isShowingDialog, !quickLook.acceptsControl, !core.palette.menuOpen,
            NSApp.modalWindow == nil
        else { return }
        let action = focusGuard.evaluateFocusCheck(
            generation: generation, isVisible: panel.isVisible, isKey: panel.isKeyWindow,
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier,
            at: ProcessInfo.processInfo.systemUptime)
        switch action {
        case .none:
            break
        case .retryFocus:
            Self.logger.notice("Palette missed initial key focus; retrying once")
            panel.makeKeyAndOrderFront(nil)
            scheduleFocusCheck()
        case .hideDeferred:
            core.paletteCoordinator.hidePalette(restoreFocus: false)
        }
    }

    private func scheduleFocusCheck() {
        let generation = focusGuard.showGeneration
        guard scheduledFocusGeneration != generation,
            let delay = focusGuard.graceRemaining(at: ProcessInfo.processInfo.systemUptime)
        else { return }
        scheduledFocusGeneration = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, scheduledFocusGeneration == generation else { return }
            scheduledFocusGeneration = nil
            checkFocus(generation: generation)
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
    private static func zoom(from event: NSEvent) -> PaletteShortcut? {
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
        _ = focusGuard.noteHide()
        endSummonSignpost()
        panel?.orderOut(nil)
        quickLook.close()
        commandEscapeTap.disable()
        core.palette.noteVisible(false)
        // Drop the multi-MB preview bitmaps, so idle RAM returns near baseline.
        ImageThumbnail.purgePreviews()
        FilePreviewThumbnail.purgePreviews()
        IconCache.purgeFitted()
        scheduleMemoryRelief()
        // Every summon starts at the root search; reset now, while nothing is on screen.
        core.palette.prepare(mode: .launcher)
        isFresh = true
        guard restoreFocus else { return }
        // Our own window first: it is still open, and activating another app would bury it.
        if let own = previousOwnWindow, own.isVisible {
            own.makeKeyAndOrderFront(nil)
        } else {
            previousApp?.activate()
        }
    }

    private func scheduleMemoryRelief() {
        memoryReliefTask?.cancel()
        memoryReliefTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: PaletteWindowController.memoryReliefDelay)
            guard !Task.isCancelled else { return }
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    private func endSummonSignpost() {
        guard let state = summonSignpost else { return }
        summonSignpost = nil
        Signposts.end("Palette.summonToKey", state)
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
        if focusGuard.shouldSuppressResignKey(
            at: ProcessInfo.processInfo.systemUptime,
            mouseButtonsDown: NSEvent.pressedMouseButtons != 0,
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        {
            scheduleFocusCheck()
            return
        }
        core.paletteCoordinator.hidePalette(restoreFocus: false)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        focusGuard.noteBecameKey()
        endSummonSignpost()
        commandEscapeTap.enable()
        panel?.level = .palette
        let generation = focusGuard.showGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusGuard.showGeneration == generation, self.isVisible else {
                return
            }
            // A re-summon leaves first responder where it was, so this gets no event.
            panel?.trackComposition()
        }
    }

    // MARK: - Private

    private func ensurePanel() -> PalettePanel {
        if let panel { return panel }
        let root = RootPaletteView().paletteEnvironment(core)
        let panel = PalettePanel(rootView: root)
        panel.delegate = self
        panel.paletteState = core.palette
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
            let palette = core.palette
            if palette.mode == .emoji, let zoom = Self.zoom(from: event) {
                palette.deliver(zoom)
                return true
            }
            guard let character = Self.commandCharacter(from: event) else { return false }
            if palette.mode == .clipboard {
                if let index = PinSlots.index(forKeyCode: event.keyCode) {
                    palette.deliver(.pinSlot(index))
                    return true
                }
                if character == "e" || character == "y" {
                    palette.deliver(character == "e" ? .editEntry : .quickLook)
                    return true
                }
            }
            switch character {
            case ",":
                self.core.settingsCoordinator.showSettings()
                return true
            // Pin. Swallowed on every screen, since ⌘. only ever means cancel to a search field.
            case ".":
                palette.deliver(.pin)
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

    /// Placed on the cursor's display — never `NSScreen.main`, which follows focus.
    private func positionPanel(_ panel: NSPanel) {
        guard let screen = NSScreen.underCursor else { return }
        let size = CGSize(width: Theme.Size.panelWidth, height: Theme.Size.panelHeight)
        let anchor = PalettePlacement.defaultAnchor(
            in: screen.visibleFrame, width: size.width, height: size.height,
            topMarginFraction: Theme.Size.paletteTopMarginFraction)
        let origin = CGPoint(x: anchor.x, y: anchor.y - size.height)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }
}
