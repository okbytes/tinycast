import SwiftUI

struct RootPaletteView: View {
    @Environment(AppCore.self) private var core
    @Environment(PaletteState.self) private var vm
    @Environment(AppSettings.self) private var settings
    @FocusState private var searchFocused: Bool
    /// Which in-window menu is open; at most one, so the state cannot disagree with itself.
    @State private var openMenu: OpenMenu?
    /// Highlighted row of whichever menu is open; each open path sets where it starts.
    @State private var menuSelection = 0
    @State private var menuPanel = MenuPanelController()
    /// The palette's own window, reported by `WindowReader`; the menu hangs off its frame.
    @State private var hostWindow: NSWindow?

    private static let menuPageRows = 8

    /// Compact vs. full; the source of truth is on `AppCore`, so the two can't disagree.
    private var isCollapsed: Bool { core.paletteCoordinator.paletteIsCollapsed }

    private var host: PaletteHost {
        PaletteHost(core: core, vm: vm, openActions: openActions, rowsMoved: rowsMoved)
    }

    /// The current mode's screen: its rows are the visible order the flat selection indexes.
    private var screen: any PaletteScreen {
        switch vm.mode {
        case .launcher: LauncherScreen(host: host)
        case .uninstall: UninstallScreen(host: host)
        case .emoji: EmojiScreen(host: host)
        case .clipboard: ClipboardScreen(host: host)
        case .dictionary: DictionaryScreen(host: host)
        case .calculatorHistory: CalculatorHistoryScreen(host: host)
        }
    }

    /// Keyed off the mode, not `screen`, which would read the query in the header's body.
    private var headerMenu: PaletteHeaderMenu? {
        // The compact bar draws no header controls, so ⌘P has no button to hang a menu off.
        guard !isCollapsed else { return nil }
        return switch vm.mode {
        case .clipboard: ClipboardScreen.headerMenu(vm)
        case .emoji: EmojiScreen.headerMenu(vm)
        case .launcher, .uninstall, .dictionary, .calculatorHistory: nil
        }
    }

    /// Selection clamped into the results: one source for highlight, preview and activation.
    private func selection(count: Int) -> Int {
        count == 0 ? 0 : min(max(vm.selection, 0), count - 1)
    }

    /// Takes a resolved screen — reaching `rows` costs a list build, so callers resolve it once.
    private func selection(in screen: any PaletteScreen) -> Int {
        selection(count: screen.rows.count)
    }

    private var menuOpen: Bool { openMenu != nil }

    // MARK: - Popover menu content

    /// The one source every menu path addresses rows through, so none can disagree.
    private var menuContent: PaletteMenuContent? {
        switch openMenu {
        case .actions:
            let screen = screen
            return screen.menuContent(
                at: selection(in: screen), searchQuery: ActionMenuSearchQuery(vm.menuQuery),
                menuSelection: $menuSelection,
                onActivate: activateMenuItem)
        case .header:
            guard let menu = headerMenu else { return nil }
            let query = ActionMenuSearchQuery(vm.menuQuery)
            let filtered = menu.content().matching(query)
            return PaletteMenuContent(
                popover: filtered.content, selection: $menuSelection, width: menu.width,
                search: PopoverMenu.Search(placeholder: "Search…", placement: .top),
                onActivate: activateMenuItem,
                preferredSelection: query.isEmpty ? menu.activeRow : filtered.bestMatch)
        case nil: return nil
        }
    }

    var body: some View {
        // Nothing here reads the query, the selection or the scroll intent: a keystroke re-renders
        // `ScreenContent` and `ActionGroup`, which resolve the screen in their own bodies, and leaves
        // this shell alone. See docs/features/palette.md.
        // One header position, so focus survives the swap.
        keyHandlers(
            stateObservers(
                Group {
                    if isCollapsed {
                        Color.clear
                    } else {
                        ScreenContent(resolve: { screen })
                            .environment(\.selectionHasKeyboard, !menuOpen)
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) { header }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !isCollapsed { bottomBar }
                }
                // The menu lives in its own window; this only reports the one to hang it from.
                .background(WindowReader { hostWindow = $0 })
                .overlay {
                    Theme.Colors.dialogDimming
                        .opacity(core.isDimmingPaletteForDialog ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .animation(
                    .easeOut(
                        duration: core.isDimmingPaletteForDialog
                            ? Theme.Duration.dialogEnter : Theme.Duration.dialogExit),
                    value: core.isDimmingPaletteForDialog
                )
                .palettePanel(collapsed: isCollapsed)))
    }

    /// Rows moved under the selection, which can also change an open Actions menu's own rows.
    private func rowsMoved() {
        vm.scrollIntent = ScrollIntent(kind: .follow)
        guard openMenu == .actions else { return }
        syncMenuPanel(presenting: false)
    }

    /// Split from `body` for the same reason `keyHandlers` is: one chain cannot carry them all.
    @ViewBuilder
    private func stateObservers(_ content: some View) -> some View {
        content
            // Every show bumps focusToken so the search field refocuses.
            .onChange(of: vm.focusToken) { searchFocused = true }
            // A preserved screen re-summons as it was left, so a menu must end with the palette.
            .modifier(PaletteHideObserver { if menuOpen { closeMenus() } })
            // Observed in its own modifier, so a keystroke never re-evaluates this body.
            .modifier(QueryObserver(onChange: queryChanged))
            // A narrower list means the old index points at a different row, or at none.
            .onChange(of: vm.filterRevision) { land() }
            .onChange(of: vm.mode) {
                vm.resetFilters()
                if menuOpen { closeMenus() }
                land()
                searchFocused = true
            }
            // `prepare` may change nothing else, so this still lands the list as freshly opened.
            .onChange(of: vm.resetToken) {
                if menuOpen { closeMenus() }
                land()
            }
            // Chords AppKit resolves first. See `PaletteWindowController.makePanel`.
            .onChange(of: vm.delivery) {
                if let shortcut = vm.delivery?.shortcut { _ = perform(shortcut) }
            }
            .onChange(of: vm.queryRewriteToken) {
                if menuOpen { closeMenus() }
                searchFocused = true
                // Next turn, past the refocus that selects all, so typing extends the answer.
                Task { @MainActor in (hostWindow as? PalettePanel)?.moveFieldEditorCaretToEnd() }
            }
            // One optional makes "exactly one menu" structural; this only presents it.
            .onChange(of: openMenu) {
                guard menuOpen else { return }
                syncMenuPanel(presenting: true)
            }
            // The hosted tree is its own hierarchy, so the highlight has to be pushed into it.
            .onChange(of: menuSelection) { syncMenuPanel(presenting: false) }
            .onChange(of: vm.menuQuery) { menuQueryChanged() }
            .onDisappear { menuPanel.hide() }
            // The first show builds this view after `prepare`, so no handler saw that reset.
            .onAppear {
                searchFocused = true
                land()
            }
            // Several paths flip `paletteIsCollapsed`, so resize the window to match.
            .onChange(of: core.paletteCoordinator.paletteIsCollapsed) {
                core.paletteCoordinator.syncPaletteSize()
            }
    }

    /// Split from `body`: one chain of this length is past what the type-checker will infer.
    @ViewBuilder
    private func keyHandlers(_ content: some View) -> some View {
        content
            // Repeat included: holding the key keeps stepping, as the bare-key form does.
            .onKeyPress(
                keys: [.downArrow, .upArrow, .home, .end, .pageUp, .pageDown],
                phases: [.down, .repeat]
            ) { press in
                handleVerticalNavigation(press)
            }
            // Horizontal arrows step the grid; elsewhere they stay with the caret.
            .onKeyPress(keys: [.leftArrow], phases: [.down, .repeat]) { press in
                if menuOpen { return .handled }
                guard !vm.isComposing, press.modifiers.isDisjoint(with: [.command, .control, .option, .shift])
                else { return .ignored }
                return moveHorizontally(-1) ? .handled : .ignored
            }
            .onKeyPress(keys: [.rightArrow], phases: [.down, .repeat]) { press in
                if menuOpen { return .handled }
                guard !vm.isComposing, press.modifiers.isDisjoint(with: [.command, .control, .option, .shift])
                else { return .ignored }
                return moveHorizontally(1) ? .handled : .ignored
            }
            // Plain ↵ runs an open menu's row or the selection.
            .onKeyPress(keys: [.return, KeyEquivalent("\u{3}")], phases: .down) { press in
                let command = press.modifiers.contains(.command)
                let option = press.modifiers.contains(.option)
                if menuOpen, !command, !option {
                    activateMenuItem(menuSelection)
                    return .handled
                }
                guard command || option else {
                    guard !vm.isComposing, searchFocused else { return .ignored }
                    activateSelection()
                    return .handled
                }
                return performReturn(
                    command: command, control: press.modifiers.contains(.control),
                    shift: press.modifiers.contains(.shift)) ? .handled : .ignored
            }
            .onKeyPress(.escape) {
                if menuPanel.isClosing { return .handled }
                if vm.isComposing, !menuOpen { return .ignored }
                switch PaletteEscapeAction.resolve(
                    menuOpen: menuOpen, menuQuery: vm.menuQuery, query: vm.query,
                    canGoBack: vm.canGoBack,
                    behavior: settings.escapeKeyBehavior)
                {
                case .clearMenuQuery, .closeMenu:
                    escapeMenu()
                case .clearQuery:
                    vm.query = ""
                case .goBack:
                    goBack()
                case .hidePalette:
                    core.paletteCoordinator.hidePalette()
                    // This behavior promises a root search on reopen, whatever the delay says.
                    if settings.escapeKeyBehavior == .closeAndPopToRoot {
                        core.paletteCoordinator.popToRootNow()
                    }
                }
                return .handled
            }
            .onKeyPress(keys: [.tab], phases: .down) { _ in
                if menuOpen { return .handled }
                if vm.isComposing { return .ignored }
                cycleMode()
                return .handled
            }
            // ⌘K toggles the actions panel for the current selection.
            .onKeyPress(phases: .down) { press in
                guard press.modifiers.contains(.command),
                    ASCIIKeyboardLayout.matches(press.key, character: "k")
                else { return .ignored }
                toggleActions()
                return .handled
            }
            // The screen answers row chords; a bare backspace is intercepted in `sendEvent`.
            .onKeyPress(phases: .down) { press in
                let isDeleteKey = press.key == .delete || press.key == .deleteForward
                if isDeleteKey, menuOpen { return .handled }
                guard
                    let shortcut = PaletteShortcut.resolve(
                        command: press.modifiers.contains(.command),
                        shift: press.modifiers.contains(.shift),
                        option: press.modifiers.contains(.option),
                        control: press.modifiers.contains(.control),
                        isDeleteKey: isDeleteKey,
                        matches: { ASCIIKeyboardLayout.matches(press.key, character: $0) })
                else { return .ignored }
                return perform(shortcut) ? .handled : .ignored
            }
            // Never gated on the rows: an over-narrow filter empties them, and this is the way out.
            .onKeyPress(phases: .down) { press in
                guard press.modifiers.contains(.command),
                    ASCIIKeyboardLayout.matches(press.key, character: "p")
                else { return .ignored }
                return toggleHeaderMenu() ? .handled : .ignored
            }
    }

    private func headerGutter(width: CGFloat) -> some View {
        Color.clear.frame(width: width)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 0) {
            // Matches the list rows and section headers' own indent below.
            headerGutter(width: Theme.Spacing.md * 2)
            // Every sub-screen leaves the same way, so the slot reads the same on all of them.
            if vm.mode != .launcher {
                HeaderBackButton(help: backHelp, action: goBack)
            } else {
                Image(systemName: vm.mode.systemImage)
                    .font(Theme.Typography.headerIcon)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)
                    .frame(width: Theme.Size.resultRowIcon)
            }
            headerGutter(width: Theme.Spacing.lg)
            // One structural position: a field inside a branch loses first responder when it flips.
            searchField
            if let headerMenu {
                headerGutter(width: Theme.Spacing.md)
                HeaderMenuButton(
                    title: headerMenu.title, systemImage: headerMenu.systemImage,
                    isOpen: openMenu == .header, help: headerMenu.help
                ) { _ = toggleHeaderMenu() }
            }
            headerGutter(width: Theme.Spacing.md * 2)
        }
        // Identical metrics in both states, so typing can't move the search bar.
        .frame(height: Theme.Size.headerHeight)
        .modeShortcuts(isCollapsed ? shortcutModes : []) {
            core.paletteCoordinator.navigate(to: $0)
        }
        .padding(.top, Theme.Size.headerPadding)
        .frame(maxWidth: .infinity)
    }

    private var shortcutModes: [PaletteMode] {
        [.clipboard, .emoji, .calculatorHistory, .dictionary]
            .filter { $0 != .clipboard || settings.clipboardEnabled }
    }

    private var searchField: some View {
        SearchField(prompt: vm.mode.placeholder, focused: $searchFocused)
    }

    /// The Uninstall screen's primary action is destructive, so its pill isn't white.
    private var pillTint: Color {
        vm.mode == .uninstall ? Theme.Colors.destructive : .primary
    }

    private var bottomBar: some View {
        ActionGroup(
            resolve: { screen }, tint: pillTint, activate: activateSelection,
            toggleActions: toggleActions)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, Theme.Spacing.md)
        .frame(height: Theme.Size.bottomBarHeight)
    }

    /// The one path opening the Actions menu, sampling the state its rows depend on.
    private func openActions() {
        guard !isCollapsed else { return }
        let screen = screen
        let count = screen.rows.count
        let row = selection(count: count)
        guard count > 0, screen.hasPrimaryAction(at: row) else { return }
        screen.actionsWillOpen(at: row)
        open(.actions, highlighting: 0)
    }

    private func toggleActions() {
        if openMenu == .actions {
            closeMenus()
        } else {
            openActions()
        }
    }

    /// False with no filter on the header, which leaves ⌘P to the search field.
    private func toggleHeaderMenu() -> Bool {
        guard let headerMenu else { return false }
        if openMenu == .header {
            closeMenus()
        } else {
            open(.header, highlighting: headerMenu.activeRow)
        }
        return true
    }

    /// Every open path lands here, so the highlight is always stated rather than left behind.
    private func open(_ menu: OpenMenu, highlighting row: Int) {
        vm.menuQuery = ""
        menuSelection = row
        vm.noteMenuPresentation()
        openMenu = menu
        vm.menuOpen = true
    }

    private func closeMenus() {
        menuPanel.hide()
        if menuOpen { searchFocused = true }
        openMenu = nil
        vm.menuQuery = ""
        // Stated here rather than mirrored later: the window delegate reads it during this turn.
        vm.menuOpen = false
    }

    private func menuQueryChanged() {
        guard menuOpen, let content = menuContent else { return }
        let next =
            content.preferredSelection
            ?? (0..<content.rowCount).first(where: content.isSelectable) ?? 0
        guard next == menuSelection else {
            menuSelection = next
            return
        }
        syncMenuPanel(presenting: false)
    }

    /// Drives the menu's window from the two pieces of state that decide what it shows.
    private func syncMenuPanel(presenting: Bool) {
        guard menuOpen else { return }
        // A vanished row or anchor must not leave an invisible menu owning input.
        guard let content = menuContent, let corner = menuCorner, let hostWindow else {
            return closeMenus()
        }
        let view = content.view(corner)
        if presenting {
            menuPanel.show(
                view, corner: corner, parent: hostWindow, core: core,
                clipPath: content.clipPath, motion: content.motion,
                onKeyDown: handleMenuPanelKey, onDismiss: closeMenus)
        } else {
            menuPanel.update(
                view, corner: corner, core: core, clipPath: content.clipPath,
                motion: content.motion)
        }
    }

    private func handleMenuPanelKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags
        let navigationModifiers = modifiers.intersection([.command, .control, .option, .shift])
        let isComposing = (event.window?.firstResponder as? NSTextView)?.hasMarkedText() == true
        if event.charactersIgnoringModifiers == "\u{1B}" {
            if isComposing { return false }
            escapeMenu()
            return true
        }
        if !isComposing, let navKey = Self.menuNavigationKey(for: event),
            let action = PaletteShortcut.Navigation.resolve(
                key: navKey,
                command: navigationModifiers.contains(.command),
                shift: navigationModifiers.contains(.shift),
                option: navigationModifiers.contains(.option),
                control: navigationModifiers.contains(.control)),
            applyMenuNavigation(action)
        {
            return true
        }
        switch event.specialKey {
        case .some(.carriageReturn), .some(.enter):
            if isComposing { return false }
            if modifiers.contains(.command) || modifiers.contains(.option) {
                return performReturn(
                    command: modifiers.contains(.command), control: modifiers.contains(.control),
                    shift: modifiers.contains(.shift))
            }
            activateMenuItem(menuSelection)
            return true
        case .some(.tab), .some(.backTab):
            return !isComposing
        default:
            break
        }

        guard !modifiers.isDisjoint(with: [.command, .control]) else { return false }
        let character =
            ASCIIKeyboardLayout.character(for: event)?.lowercased()
            ?? event.charactersIgnoringModifiers?.lowercased()
        if !isComposing,
            let action = PaletteShortcut.Navigation.resolveControl(
                character,
                command: navigationModifiers.contains(.command),
                shift: navigationModifiers.contains(.shift),
                option: navigationModifiers.contains(.option),
                control: navigationModifiers.contains(.control)),
            applyMenuNavigation(action)
        {
            return true
        }
        if modifiers.contains(.command), character == "k" {
            toggleActions()
            return true
        }
        if modifiers.contains(.command), character == "p", toggleHeaderMenu() { return true }
        if let shortcut = PaletteShortcut.resolve(
            command: modifiers.contains(.command), shift: modifiers.contains(.shift),
            option: modifiers.contains(.option), control: modifiers.contains(.control),
            isDeleteKey: false, matches: { character == String($0).lowercased() })
        {
            return perform(shortcut)
        }
        if modifiers.contains(.command),
            (hostWindow as? PalettePanel)?.onCommandShortcut?(event) == true
        {
            return true
        }
        return false
    }

    private func escapeMenu() {
        if vm.menuQuery.isEmpty {
            closeMenus()
        } else {
            vm.menuQuery = ""
        }
    }

    private var menuCorner: MenuPanelCorner? {
        switch openMenu {
        case .actions: .bottomTrailing
        case .header: .belowHeaderTrailing
        case nil: nil
        }
    }

    // MARK: - Actions

    /// Every keystroke, from `QueryObserver`; the body itself never reads the query.
    private func queryChanged() {
        if vm.collapseQueryLineBreaks() { return }
        land()
    }

    /// Every reset lands here, so handlers that fire together agree in whatever order they run.
    private func land() {
        let landing = screen.landingSelection
        vm.selection = landing
        vm.scrollIntent = ScrollIntent(kind: landing == 0 ? .top : .center)
    }

    private func select(_ row: Int, scroll: ScrollIntent.Kind = .follow) {
        vm.selection = row
        vm.scrollIntent = ScrollIntent(kind: scroll)
    }

    /// The screen's own step where it has one, else the next row; it stops at either end.
    private func moveVertically(_ direction: Int, steps: (any PaletteScreen) -> Int = { _ in 1 }) {
        let screen = screen
        let count = screen.rows.count
        guard count > 0 else { return }
        var row = selection(count: count)
        for _ in 0..<steps(screen) {
            let next =
                screen.move(direction, axis: .vertical, from: row)
                ?? min(max(row + direction, 0), count - 1)
            if next == row { break }
            row = next
        }
        select(row)
    }

    /// ←/→: consumed only by a horizontally navigating screen, else the caret keeps them.
    private func moveHorizontally(_ delta: Int) -> Bool {
        let screen = screen
        guard let next = screen.move(delta, axis: .horizontal, from: selection(in: screen)) else {
            return false
        }
        select(next)
        return true
    }

    private func reorder(_ delta: Int) -> Bool {
        guard !isCollapsed else { return false }
        let screen = screen
        return screen.reorder(delta, at: selection(in: screen))
    }

    private static func navigationKey(for key: KeyEquivalent) -> PaletteShortcut.NavigationKey? {
        switch key {
        case .upArrow: .up
        case .downArrow: .down
        case .home: .home
        case .end: .end
        case .pageUp: .pageUp
        case .pageDown: .pageDown
        default: nil
        }
    }

    private static func menuNavigationKey(for event: NSEvent) -> PaletteShortcut.NavigationKey? {
        switch event.specialKey {
        case .some(.upArrow): .up
        case .some(.downArrow): .down
        case .some(.home): .home
        case .some(.end): .end
        case .some(.pageUp): .pageUp
        case .some(.pageDown): .pageDown
        default: nil
        }
    }

    private func handleVerticalNavigation(_ press: KeyPress) -> KeyPress.Result {
        if vm.isComposing, !menuOpen { return .ignored }
        guard let navKey = Self.navigationKey(for: press.key),
            let action = PaletteShortcut.Navigation.resolve(
                key: navKey,
                command: press.modifiers.contains(.command),
                shift: press.modifiers.contains(.shift),
                option: press.modifiers.contains(.option),
                control: press.modifiers.contains(.control))
        else { return .ignored }
        if case .reorderPin(let delta) = action {
            return reorder(delta) ? .handled : .ignored
        }
        if isCollapsed {
            guard action == .step(1) else { return .ignored }
            // The compact bar shows no selection, so Down reveals the list's first row.
            vm.selection = 0
            core.paletteCoordinator.expandFromCompact()
            return .handled
        }
        if menuOpen {
            return applyMenuNavigation(action) ? .handled : .ignored
        }
        applyNavigation(action)
        return .handled
    }

    private func applyNavigation(_ action: PaletteShortcut.Navigation) {
        switch action {
        case .step(let direction): moveVertically(direction)
        case .page(let direction): moveVertically(direction) { $0.pageRows }
        case .first: if !screen.rows.isEmpty { select(0, scroll: .top) }
        case .last:
            let count = screen.rows.count
            if count > 0 { select(count - 1) }
        // Taken before this, since a reorder works with the Actions menu open too.
        case .reorderPin: break
        }
    }

    private func applyMenuNavigation(_ action: PaletteShortcut.Navigation) -> Bool {
        switch action {
        case .step(let delta):
            moveMenu(delta)
            return true
        case .page(let direction):
            moveMenu(direction, count: Self.menuPageRows)
            return true
        case .first:
            jumpMenu(toStart: true)
            return true
        case .last:
            jumpMenu(toStart: false)
            return true
        case .reorderPin(let delta):
            return reorder(delta)
        }
    }

    /// Step the open menu's highlight across selectable rows, stopping at the ends (no wrap).
    private func moveMenu(_ direction: Int, count: Int = 1) {
        guard let content = menuContent, direction != 0, count > 0 else { return }
        var row = menuSelection
        var landed: Int?
        var remaining = count
        while remaining > 0 {
            row += direction
            guard (0..<content.rowCount).contains(row) else { break }
            if content.isSelectable(row) {
                landed = row
                remaining -= 1
            }
        }
        if let landed { menuSelection = landed }
    }

    private func jumpMenu(toStart: Bool) {
        guard let content = menuContent else { return }
        let indices = 0..<content.rowCount
        let target = toStart
            ? indices.first(where: content.isSelectable)
            : indices.last(where: content.isSelectable)
        if let target { menuSelection = target }
    }

    /// The one activation path for a menu row: run its action, then close.
    private func activateMenuItem(_ index: Int) {
        guard let content = menuContent, (0..<content.rowCount).contains(index) else { return }
        guard content.isSelectable(index) else { return }
        // Before the action: one opening a window must find the palette key again, or nothing hides it.
        closeMenus()
        // A mouse click on a row takes the caret with it; menus close back into the field.
        searchFocused = true
        content.activate(index)
    }

    /// Every row chord, however it arrived; false leaves the key to whoever is next.
    private func perform(_ shortcut: PaletteShortcut) -> Bool {
        guard !shortcut.requiresExpanded || !isCollapsed else { return false }
        let screen = screen
        guard screen.perform(shortcut, at: selection(in: screen)) else { return false }
        if shortcut.closesMenu, menuOpen { closeMenus() }
        return true
    }

    /// ↵ with ⌘ or ⌥ acts on the selected row, whether or not a menu is open over it.
    private func performReturn(command: Bool, control: Bool, shift: Bool) -> Bool {
        let screen = screen
        let selection = selection(in: screen)
        guard command else { return screen.pasteKeepingWindowOpen(at: selection) }
        if control, screen.tertiary(at: selection) { return true }
        if shift, screen.perform(.copyCalculation, at: selection) { return true }
        return screen.secondary(at: selection)
    }

    /// A ring hop leaves a step back — except the hop closing the ring on the launcher, its root.
    private func cycleMode() {
        switch PaletteTabAction.resolve(mode: vm.mode, clipboardEnabled: settings.clipboardEnabled) {
        case .carryQuery(.launcher):
            vm.mode = .launcher
            vm.resetNavigation()
        case .carryQuery(let mode): vm.pushCarryingQuery(mode: mode)
        }
    }

    /// Never promises a step the click does not take: a root screen closes rather than backs.
    private var backHelp: String {
        let escape = vm.canGoBack ? "Esc to go back" : "Esc to close"
        return "\(escape) or ⌘ Esc to go to root search"
    }

    private func goBack() {
        if !vm.pop() { core.paletteCoordinator.hidePalette() }
    }

    private func activateSelection() {
        // Nothing is visibly selected when collapsed, so type or press ↓ first.
        guard !isCollapsed else { return }
        let screen = screen
        screen.activate(at: selection(in: screen))
    }

}

/// The palette's in-window menus. One optional of these is the whole "only one is open" invariant.
private enum OpenMenu {
    case actions
    case header
}

/// Resolves the screen in its own body: the query and the selection are read here, so a keystroke
/// or an arrow key re-renders the list and not the shell around it.
private struct ScreenContent: View {
    @Environment(PaletteState.self) private var vm
    let resolve: () -> any PaletteScreen

    var body: some View {
        let screen = resolve()
        let count = screen.rows.count
        let selection = count == 0 ? 0 : min(max(vm.selection, 0), count - 1)
        screen.body(selection: selection)
    }
}

/// Observes the query in its own body, so the handler runs without re-rendering the shell.
private struct QueryObserver: ViewModifier {
    @Environment(PaletteState.self) private var vm
    let onChange: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: vm.query) { onChange() }
    }
}

/// Reads visibility in its own body, so a summon never re-renders the palette's.
private struct PaletteHideObserver: ViewModifier {
    @Environment(PaletteState.self) private var vm
    let onHide: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: vm.isVisible) { _, visible in
            if !visible { onHide() }
        }
    }
}
