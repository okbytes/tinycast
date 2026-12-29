import SwiftUI

struct RootPaletteView: View {
    @Environment(AppCore.self) private var core
    @Environment(PaletteState.self) private var vm
    @Environment(AppIndex.self) private var appIndex
    @Environment(ClipboardStore.self) private var store
    @Environment(VisibilityStore.self) private var visibility
    @Environment(CalculatorHistoryStore.self) private var calcHistory
    /// Observed so the card re-evaluates when a snapshot lands or consent changes.
    @Environment(CurrencyRateStore.self) private var currencyRates
    @Environment(EmojiIndex.self) private var emojiIndex
    @Environment(FrequentEmojiStore.self) private var frequentEmoji
    @Environment(DictionarySession.self) private var dictionary
    @Environment(UninstallSession.self) private var uninstall
    @Environment(AppSettings.self) private var settings
    @FocusState private var searchFocused: Bool
    /// Which in-window menu is open; at most one, so the state cannot disagree with itself.
    @State private var openMenu: OpenMenu?
    /// Sampled once by `openActions`, so the running-only rows can't appear while the menu is up.
    @State private var selectionIsRunning = false
    /// Highlighted row of whichever menu is open; each open path sets where it starts.
    @State private var menuSelection = 0
    @State private var menuPanel = MenuPanelController()
    /// The palette's own window, reported by `WindowReader`; the menu hangs off its frame.
    @State private var hostWindow: NSWindow?

    private static let listPageRows = 8
    private static let gridPageRows = 4

    /// Compact vs. full; the source of truth is on `AppCore`, so the two can't disagree.
    private var isCollapsed: Bool { core.paletteCoordinator.paletteIsCollapsed }

    /// The current mode's screen: its rows are the visible order the flat selection indexes.
    private var screen: any PaletteScreen {
        switch vm.mode {
        case .launcher:
            return LauncherScreen(
                appIndex: appIndex, visibility: visibility,
                currencyRates: currencyRates, core: core, vm: vm, running: selectionIsRunning,
                openActions: openActions,
                scrollToFollow: { vm.scrollIntent = ScrollIntent(kind: .follow) })
        case .uninstall:
            return UninstallScreen(
                session: uninstall, core: core, vm: vm, openActions: openActions)
        case .emoji:
            return EmojiScreen(
                index: emojiIndex, frequent: frequentEmoji, pinned: core.pinnedEmoji, core: core, vm: vm,
                openActions: openActions)
        case .clipboard:
            return ClipboardScreen(
                store: store, core: core, vm: vm, openActions: openActions,
                scrollToFollow: { vm.scrollIntent = ScrollIntent(kind: .follow) })
        case .dictionary:
            return DictionaryScreen(session: dictionary, core: core, vm: vm)
        case .calculatorHistory:
            return CalculatorHistoryScreen(
                history: calcHistory, currencyRates: currencyRates, core: core, vm: vm,
                openActions: openActions)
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

    /// The clipboard type filter's rows; activating one is the only way the filter changes.
    private var clipboardFilterContent: PopoverMenuContent {
        PopoverMenuContent(
            items: ClipboardFilter.allCases.enumerated().map { index, filter in
                PopoverMenuItem(
                    title: filter.title, systemImage: filter.systemImage,
                    startsSection: index == 1
                ) {
                    vm.clipboardFilter = filter
                }
            })
    }

    /// All Categories stays above the divider; the remaining rows match their section order.
    private var emojiCategoryContent: PopoverMenuContent {
        PopoverMenuContent(
            items: EmojiCategoryFilter.allCases.enumerated().map { index, filter in
                PopoverMenuItem(
                    title: filter.title, systemImage: filter.systemImage,
                    startsSection: index == 1
                ) {
                    vm.emojiCategoryFilter = filter
                }
            })
    }

    /// The one source every menu path addresses rows through, so none can disagree.
    private var menuContent: PaletteMenuContent? {
        switch openMenu {
        case .actions:
            let screen = screen
            return screen.menuContent(
                at: selection(in: screen), searchQuery: ActionMenuSearchQuery(vm.menuQuery),
                menuSelection: $menuSelection,
                onActivate: activateMenuItem)
        case .clipboardFilter:
            return headerMenu(
                clipboardFilterContent, width: Theme.Size.clipboardFilterMenuWidth)
        case .emojiCategory:
            return headerMenu(emojiCategoryContent, width: Theme.Size.emojiCategoryMenuWidth)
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
                    }
                }
                .safeAreaInset(edge: .top, spacing: 0) { header }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if !isCollapsed { bottomBar }
                }
                // The menu lives in its own window; this only reports the one to hang it from.
                .background(WindowReader { hostWindow = $0 })
                // The window's frame is the size source, so the glass and clip stay matched.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(Theme.Colors.panelScrim)
                .background(GlassEffectView())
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
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))))
    }

    /// The emoji grid's observers, split out so `stateObservers` stays within type-checker reach.
    @ViewBuilder
    private func emojiObservers(_ content: some View) -> some View {
        content
            .onChange(of: vm.emojiCategoryFilter) { land() }
            .onChange(of: core.pinnedEmoji.revision) { emojiGridChanged() }
            // Gated on the mode: resolving the screen here would read the query on every keystroke.
            .onChange(of: vm.mode == .emoji ? (screen as? EmojiScreen)?.frequentlyUsed : nil) { old, new in
                guard let old, let new else { return }
                (screen as? EmojiScreen)?.frequentlyUsedChanged(from: old, to: new)
                emojiGridChanged()
            }
            .onChange(of: settings.emojiGridColumns) { emojiGridChanged() }
            // ⌘0 / ⌘+ / ⌘- arrive as a token, like ⌘. does. See `PaletteState.emojiGridZoomToken`.
            .onChange(of: vm.emojiGridZoomToken) {
                guard let zoom = vm.emojiGridZoom else { return }
                (screen as? EmojiScreen)?.zoom(zoom)
            }
    }

    /// Pins and density move cells under the selection, and can change an open Actions menu's rows.
    private func emojiGridChanged() {
        guard vm.mode == .emoji else { return }
        vm.scrollIntent = ScrollIntent(kind: .follow)
        refreshActionsMenu()
    }

    /// Split from `body` for the same reason `keyHandlers` is: one chain cannot carry them all.
    @ViewBuilder
    private func stateObservers(_ content: some View) -> some View {
        emojiObservers(content)
            // Every show bumps focusToken so the search field refocuses.
            .onChange(of: vm.focusToken) { searchFocused = true }
            // A preserved screen re-summons as it was left, so a menu must end with the palette.
            .modifier(PaletteHideObserver { if menuOpen { closeMenus() } })
            // Observed in its own modifier, so a keystroke never re-evaluates this body.
            .modifier(QueryObserver(onChange: queryChanged))
            // A narrower list means the old index points at a different row, or at none.
            .onChange(of: vm.clipboardFilter) { land() }
            .onChange(of: vm.mode) {
                vm.clipboardFilter = .all
                vm.emojiCategoryFilter = .all
                if menuOpen { closeMenus() }
                land()
                searchFocused = true
                // Every way out of the Uninstall screen: back chevron, bare backspace, a fresh summon.
                if vm.mode != .uninstall { uninstall.cancel() }
                if vm.mode == .dictionary {
                    dictionary.lookUp(vm.query)
                } else {
                    dictionary.reset()
                }
            }
            // `prepare` may change nothing else, so this still lands the list as freshly opened.
            .onChange(of: vm.resetToken) {
                if menuOpen { closeMenus() }
                land()
            }
            // ⌘. arrives as a token rather than a key press. See `PaletteState.pinChordToken`.
            .onChange(of: vm.pinChordToken) { performShortcut(.pin) }
            .onChange(of: vm.clipboardShortcutToken) {
                guard vm.mode == .clipboard, let shortcut = vm.clipboardShortcut else { return }
                if menuOpen { closeMenus() }
                performShortcut(shortcut)
            }
            .onChange(of: vm.queryRewriteToken) {
                if menuOpen { closeMenus() }
                searchFocused = true
                // Next turn, past the refocus that selects all, so typing extends the answer.
                Task { @MainActor in (hostWindow as? PalettePanel)?.moveFieldEditorCaretToEnd() }
            }
            // ⌘1…⌘0 arrives as a slot index from AppKit keyCode matching.
            .onChange(of: vm.pinSlotToken) {
                if let index = vm.pinSlotIndex { performShortcut(.pinSlot(index)) }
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
                let screen = screen
                guard command || option else {
                    guard !vm.isComposing, searchFocused else { return .ignored }
                    activateSelection()
                    return .handled
                }
                let selection = selection(in: screen)
                if command, press.modifiers.contains(.control), screen.tertiary(at: selection) {
                    return .handled
                }
                if command, press.modifiers.contains(.shift),
                    screen.perform(.copyCalculation, at: selection)
                {
                    return .handled
                }
                if command { return screen.secondary(at: selection) ? .handled : .ignored }
                return screen.pasteKeepingWindowOpen(at: selection) ? .handled : .ignored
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
                // The Actions menu has no anchor in the compact bar, so swallow ⌘K there.
                guard !isCollapsed else { return .handled }
                let screen = screen
                guard !screen.rows.isEmpty else { return .handled }
                // An error calc card is the selection but has no actions — don't open an empty panel.
                guard screen.hasPrimaryAction(at: selection(in: screen)) else { return .handled }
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
                guard !shortcut.requiresExpanded || !isCollapsed else { return .ignored }
                let screen = screen
                guard screen.perform(shortcut, at: selection(in: screen)) else { return .ignored }
                if shortcut.closesMenu, menuOpen { closeMenus() }
                return .handled
            }
            // Never gated on the rows: an over-narrow filter empties them, and this is the way out.
            .onKeyPress(phases: .down) { press in
                guard press.modifiers.contains(.command),
                    ASCIIKeyboardLayout.matches(press.key, character: "p")
                else { return .ignored }
                return performFilterAction() ? .handled : .ignored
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
                    .frame(width: Theme.Size.headerIconSlot)
            }
            // slot + xl equals a row's icon + lg, so the query starts where the row titles do.
            headerGutter(width: Theme.Spacing.xl)
            // One structural position: a field inside a branch loses first responder when it flips.
            searchField
            // Keyed off the mode, which says which screen is up; the field just flexes narrower.
            if !isCollapsed, vm.mode == .clipboard {
                headerGutter(width: Theme.Spacing.md)
                ClipboardFilterButton(
                    filter: vm.clipboardFilter, isOpen: openMenu == .clipboardFilter,
                    action: toggleClipboardFilter)
            }
            if !isCollapsed, vm.mode == .emoji {
                headerGutter(width: Theme.Spacing.md)
                HeaderMenuButton(
                    title: vm.emojiCategoryFilter.title,
                    systemImage: vm.emojiCategoryFilter.systemImage,
                    isOpen: openMenu == .emojiCategory,
                    help: "Filter by category  ⌘P",
                    action: toggleEmojiCategory)
            }
            headerGutter(width: Theme.Spacing.md * 2)
        }
        // Identical metrics in both states, so typing can't move the search bar.
        .frame(height: Theme.Size.headerHeight)
        .padding(.top, Theme.Size.headerPadding)
        .frame(maxWidth: .infinity)
    }

    private var searchPrompt: String {
        vm.mode.placeholder
    }

    private var searchField: some View {
        SearchField(prompt: searchPrompt, focused: $searchFocused)
    }

    /// The Uninstall screen's primary action is destructive, so its pill isn't white.
    private var pillTint: Color {
        vm.mode == .uninstall ? Theme.Colors.destructive : .primary
    }

    private var bottomBar: some View {
        // Floating controls, no bar; the edge dissolve ghosts the rows passing beneath.
        ActionGroup(
            resolve: { screen }, tint: pillTint, activate: activateSelection,
            toggleActions: toggleActions)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, Theme.Spacing.md)
        .frame(height: Theme.Size.bottomBarHeight)
    }

    /// The one path opening the Actions menu, sampling the state its rows depend on.
    private func openActions() {
        let launcher = screen as? LauncherScreen
        selectionIsRunning = launcher.map { $0.isRunning(at: selection(in: $0)) } ?? false
        open(.actions, highlighting: 0)
    }

    private func toggleActions() {
        if openMenu == .actions {
            closeMenus()
        } else {
            openActions()
        }
    }

    /// Opens on the active filter, so the current value is the highlighted row like a pop-up's.
    private func toggleClipboardFilter() {
        if openMenu == .clipboardFilter {
            closeMenus()
            return
        }
        let active = ClipboardFilter.allCases.firstIndex(of: vm.clipboardFilter) ?? 0
        open(.clipboardFilter, highlighting: active)
    }

    private func performFilterAction() -> Bool {
        switch PaletteFilterAction.resolve(collapsed: isCollapsed, mode: vm.mode) {
        case .clipboardFilter: toggleClipboardFilter()
        case .emojiCategory: toggleEmojiCategory()
        case .ignored: return false
        }
        return true
    }

    private func toggleEmojiCategory() {
        if openMenu == .emojiCategory {
            closeMenus()
            return
        }
        let active = EmojiCategoryFilter.allCases.firstIndex(of: vm.emojiCategoryFilter) ?? 0
        open(.emojiCategory, highlighting: active)
    }

    /// Every header menu states its own width, so resizing one never moves another.
    private func headerMenu(
        _ popover: PopoverMenuContent, width: CGFloat
    ) -> PaletteMenuContent {
        let filtered = popover.matching(ActionMenuSearchQuery(vm.menuQuery))
        return PaletteMenuContent(
            popover: filtered.content, selection: $menuSelection, width: width,
            search: PopoverMenu.Search(placeholder: "Search…", placement: .top),
            onActivate: activateMenuItem, preferredSelection: filtered.bestMatch)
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
        guard let content = menuContent, let corner = menuCorner else {
            menuPanel.hide()
            return
        }
        let view = content.view(corner)
        if presenting, let hostWindow {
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
            let screen = screen
            let selection = selection(in: screen)
            if modifiers.contains([.command, .control]), screen.tertiary(at: selection) { return true }
            if modifiers.contains([.command, .shift]),
                screen.perform(.copyCalculation, at: selection)
            {
                return true
            }
            if modifiers.contains(.command) { return screen.secondary(at: selection) }
            if modifiers.contains(.option) {
                return screen.pasteKeepingWindowOpen(at: selection)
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
        if modifiers.contains(.command), character == "p", performFilterAction() { return true }
        if let shortcut = PaletteShortcut.resolve(
            command: modifiers.contains(.command), shift: modifiers.contains(.shift),
            option: modifiers.contains(.option), control: modifiers.contains(.control),
            isDeleteKey: false, matches: { character == String($0).lowercased() })
        {
            let screen = screen
            guard screen.perform(shortcut, at: selection(in: screen)) else { return false }
            if shortcut.closesMenu { closeMenus() }
            return true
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

    /// An action can remove the last visible pin; never leave an invisible menu owning input.
    private func refreshActionsMenu() {
        guard openMenu == .actions else { return }
        guard menuContent != nil else {
            closeMenus()
            return
        }
        syncMenuPanel(presenting: false)
    }

    private var menuCorner: MenuPanelCorner? {
        switch openMenu {
        case .actions: .bottomTrailing
        case .clipboardFilter, .emojiCategory: .belowHeaderTrailing
        case nil: nil
        }
    }

    // MARK: - Actions

    /// Every keystroke, from `QueryObserver`; the body itself never reads the query.
    private func queryChanged() {
        if vm.collapseQueryLineBreaks() { return }
        land()
        if vm.mode == .dictionary { dictionary.lookUp(vm.query) }
    }

    /// Every reset lands here, so handlers that fire together agree in whatever order they run.
    private func land() {
        let landing = screen.landingSelection
        vm.selection = landing
        vm.scrollIntent = ScrollIntent(kind: landing == 0 ? .top : .center)
    }

    private func move(_ delta: Int, in screen: any PaletteScreen) {
        let count = screen.rows.count
        guard count > 0 else { return }
        vm.selection = min(max(selection(count: count) + delta, 0), count - 1)
        vm.scrollIntent = ScrollIntent(kind: .follow)
    }

    /// ↑/↓: the screen's own move where it has one, else a linear step through the rows.
    private func moveVertically(_ delta: Int) -> KeyPress.Result {
        let screen = screen
        guard let next = screen.move(delta, axis: .vertical, from: selection(in: screen)) else {
            move(delta, in: screen)
            return .handled
        }
        vm.selection = next
        vm.scrollIntent = ScrollIntent(kind: .follow)
        return .handled
    }

    /// ←/→: consumed only by a horizontally navigating screen, else the caret keeps them.
    private func moveHorizontally(_ delta: Int) -> Bool {
        let screen = screen
        guard let next = screen.move(delta, axis: .horizontal, from: selection(in: screen)) else {
            return false
        }
        vm.selection = next
        vm.scrollIntent = ScrollIntent(kind: .follow)
        return true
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
            return movePin(delta) ?? .ignored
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
        return applyNavigation(action)
    }

    private func applyNavigation(_ action: PaletteShortcut.Navigation) -> KeyPress.Result {
        switch action {
        case .step(let delta):
            return moveVertically(delta)
        case .page(let direction):
            return pageVertically(direction)
        case .first:
            let screen = screen
            guard !screen.rows.isEmpty else { return .handled }
            vm.selection = 0
            vm.scrollIntent = ScrollIntent(kind: .top)
            return .handled
        case .last:
            let screen = screen
            let count = screen.rows.count
            guard count > 0 else { return .handled }
            vm.selection = count - 1
            vm.scrollIntent = ScrollIntent(kind: .follow)
            return .handled
        case .reorderPin:
            return .ignored
        }
    }

    /// ⌥↑/↓ and Page Up/Down: four visual rows on the grid, eight rows in list modes.
    private func pageVertically(_ direction: Int) -> KeyPress.Result {
        let screen = screen
        let count = screen.rows.count
        guard count > 0 else { return .handled }
        var current = selection(count: count)
        if let stepped = screen.move(direction, axis: .vertical, from: current) {
            current = stepped
            for _ in 1..<Self.gridPageRows {
                guard let next = screen.move(direction, axis: .vertical, from: current),
                    next != current
                else { break }
                current = next
            }
            vm.selection = current
            vm.scrollIntent = ScrollIntent(kind: .follow)
            return .handled
        }
        move(direction * Self.listPageRows, in: screen)
        return .handled
    }

    /// Claimed whole on the emoji grid, so a press at an end cannot reach the caret.
    private func movePin(_ delta: Int) -> KeyPress.Result? {
        guard !isCollapsed, let emoji = screen as? EmojiScreen else { return nil }
        emoji.movePin(delta, at: selection(in: emoji))
        return .handled
    }

    private func applyMenuNavigation(_ action: PaletteShortcut.Navigation) -> Bool {
        switch action {
        case .step(let delta):
            moveMenu(delta)
            return true
        case .page(let direction):
            moveMenu(direction, count: Self.listPageRows)
            return true
        case .first:
            jumpMenu(toStart: true)
            return true
        case .last:
            jumpMenu(toStart: false)
            return true
        case .reorderPin(let delta):
            guard vm.mode == .emoji else { return false }
            _ = movePin(delta)
            return true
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

    /// For the chords the panel hands over as tokens, which work while a menu is open.
    private func performShortcut(_ shortcut: PaletteShortcut) {
        let screen = screen
        _ = screen.perform(shortcut, at: selection(in: screen))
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
    case clipboardFilter
    case emojiCategory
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

/// The footer control group: primary action and the Actions toggle over one feathered blur.
/// Resolves the screen itself, for the same reason `ScreenContent` does.
private struct ActionGroup: View {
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
            HStack(spacing: 2) {
                BarButton(action: activate) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text(screen.primaryActionTitle)
                            .font(Theme.Typography.bar)
                            .foregroundStyle(tint)
                        KeyCapChip(text: "↵", style: .outline)
                    }
                }
                BarButton(action: toggleActions) {
                    HStack(spacing: Theme.Spacing.sm) {
                        Text("Actions")
                            .font(Theme.Typography.bar)
                            .foregroundStyle(Theme.Colors.textSecondary)
                        HStack(spacing: Theme.Spacing.xxs) {
                            KeyCapChip(text: "⌘", style: .outline)
                            KeyCapChip(text: "K", style: .outline)
                        }
                    }
                }
            }
            .featheredBlur()
        }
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

/// Owns the field's binding: SwiftUI reads a binding's value when it diffs the field, and that read
/// must register here, not on the shell.
private struct SearchField: View {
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

/// Hover state lives here, so lighting the chevron never re-renders the header around it.
private struct HeaderBackButton: View {
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(Theme.Typography.headerIcon)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(hovered ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .frame(width: Theme.Size.headerIconSlot)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(.easeOut(duration: Theme.Duration.hover), value: hovered)
        .help(help)
    }
}
