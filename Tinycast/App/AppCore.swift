import AppKit

/// Single owner of every long-lived manager. Wired up once from the app delegate.
@MainActor
@Observable
final class AppCore {
    static let shared = AppCore()

    let launcherRanking: LauncherRankingStore
    let appIndex: AppIndex
    let clipboardStore = ClipboardStore()
    let clipboardManager: ClipboardManager
    let hotKeys = HotKeyManager()
    let keyRemap = KeyRemapManager()
    /// Feeds Dock recovery and its log alike, so neither depends on the other running.
    @ObservationIgnored private let dockSampler: AXScreens.Sampler
    let windowMover: WindowMover
    let dockReservationMonitor = DockReservationMonitor()
    let settings: AppSettings
    /// Mirrors settings into settings.json, from the first scan on.
    @ObservationIgnored private var settingsFile: SettingsFileRepository?
    /// The file's launcher items, kept to apply a waiting record once its item turns up.
    @ObservationIgnored private var launcherSettingsFile: LauncherSettingsFile?
    private(set) var settingsFileIssues: [SettingsFileIssue] = []
    @ObservationIgnored private var hasScannedApps = false
    @ObservationIgnored private var appearanceObservation: NSKeyValueObservation?
    @ObservationIgnored private let iconStyle = IconStyleMonitor()
    let visibility = VisibilityStore()
    let aliases = AliasStore()
    let calcHistory = CalculatorHistoryStore()
    let currencyRates = CurrencyRateStore()
    let regionNumberFormat = RegionNumberFormatMonitor()
    let emojiIndex = EmojiIndex()
    let frequentEmoji = FrequentEmojiStore()
    let pinnedEmoji = PinnedEmojiStore()
    let runningApps = RunningAppsMonitor()
    let palette = PaletteState()
    let dictionary = DictionarySession()
    let activationPolicy = ActivationPolicy()
    let uninstall = UninstallSession()

    @ObservationIgnored private(set) lazy var paletteCoordinator = PaletteCoordinator(
        palette: palette, appIndex: appIndex, windowController: windowController)
    /// Its own window and lifecycle: neither coordinator shows or closes the other's surface.
    @ObservationIgnored private(set) lazy var settingsCoordinator = SettingsCoordinator(core: self)
    @ObservationIgnored private(set) lazy var onboardingCoordinator = OnboardingCoordinator(
        core: self)
    @ObservationIgnored private(set) lazy var systemActionCoordinator = SystemActionCoordinator(
        paletteCoordinator: paletteCoordinator, core: self)
    @ObservationIgnored private(set) lazy var uninstallCoordinator = UninstallCoordinator(
        session: uninstall, palette: palette, paletteCoordinator: paletteCoordinator,
        appIndex: appIndex, runningApps: runningApps, hotKeys: hotKeys, visibility: visibility,
        ranking: launcherRanking, aliases: aliases, core: self)
    @ObservationIgnored private(set) lazy var windowCommandCoordinator = WindowCommandCoordinator(
        settings: settings, paletteCoordinator: paletteCoordinator, windowMover: windowMover)
    @ObservationIgnored private(set) lazy var folderCommandCoordinator = FolderCommandCoordinator(
        settings: settings, appIndex: appIndex, hotKeys: hotKeys, visibility: visibility, ranking: launcherRanking,
        aliases: aliases, paletteCoordinator: paletteCoordinator, core: self)

    @ObservationIgnored private(set) lazy var launcherCoordinator = LauncherCoordinator(
        ranking: launcherRanking, windowController: windowController,
        paletteCoordinator: paletteCoordinator,
        systemActionCoordinator: systemActionCoordinator,
        windowCommandCoordinator: windowCommandCoordinator,
        core: self)
    @ObservationIgnored private(set) lazy var clipboardCoordinator = ClipboardCoordinator(
        clipboardStore: clipboardStore, clipboardManager: clipboardManager, settings: settings,
        appIndex: appIndex, palette: palette, windowController: windowController,
        paletteCoordinator: paletteCoordinator, core: self)
    @ObservationIgnored private(set) lazy var emojiCoordinator = EmojiCoordinator(
        frequentEmoji: frequentEmoji, windowController: windowController,
        paletteCoordinator: paletteCoordinator)
    @ObservationIgnored private(set) lazy var calculatorCoordinator = CalculatorCoordinator(
        calcHistory: calcHistory, paletteCoordinator: paletteCoordinator, core: self)
    @ObservationIgnored private(set) lazy var cameraCoordinator = CameraCoordinator(core: self)
    @ObservationIgnored private(set) lazy var dictionaryCoordinator = DictionaryCoordinator(
        paletteCoordinator: paletteCoordinator)

    @ObservationIgnored private lazy var windowController = PaletteWindowController(core: self)
    @ObservationIgnored private lazy var messageHUD = MessageHUDController()
    private(set) var isShowingDialog = false
    var isDimmingPaletteForDialog: Bool { isShowingDialog && windowController.isVisible }
    /// Every confirmation, report and prompt; it also stops a held hotkey stacking them.
    @ObservationIgnored private lazy var dialogs = DialogController(
        onPresentationChanged: { [weak self] isPresenting in
            guard let self else { return }
            isShowingDialog = isPresenting
        })
    private let healthTicker = HealthTicker()

    private init() {
        let launcherRanking = LauncherRankingStore()
        let settings = AppSettings()
        let dockSampler = AXScreens.Sampler()
        self.launcherRanking = launcherRanking
        self.settings = settings
        self.dockSampler = dockSampler
        windowMover = WindowMover(sampler: dockSampler)
        appIndex = AppIndex(ranking: launcherRanking, aliases: aliases)
        let clipboardManager = ClipboardManager(store: clipboardStore, settings: settings)
        self.clipboardManager = clipboardManager
    }

    func start() {
        Signposts.interval("AppCore.start") {
            // Shorten AppKit's ~2–3s tooltip delay; registration domain, so a user default wins.
            UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 250])
            NSApp.setActivationPolicy(.accessory)
            observeEffectiveAppearance()
            pinnedEmoji.onPersistenceFailure = { [weak self] in
                self?.showMessage("Couldn't save Emoji & Symbols pins", tone: .danger)
            }
            frequentEmoji.onPersistenceFailure = { [weak self] in
                self?.showMessage("Couldn't save Emoji & Symbols history", tone: .danger)
            }
            calcHistory.onPersistenceFailure = { [weak self] in
                self?.showMessage("Couldn't save Calculator history", tone: .danger)
            }
            launcherRanking.onPersistenceFailure = { [weak self] in
                self?.showMessage("Couldn't save launcher ranking", tone: .danger)
            }
            clipboardStore.appName = { [weak appIndex] bundleID in
                appIndex?.apps.first { $0.kind == .application && $0.bundleID == bundleID }?.name
            }
            clipboardStore.onPersistenceFailure = { [weak self] in
                self?.showMessage($0, tone: .danger)
            }
            Paster.willWriteGeneral = { [weak self] in
                self?.clipboardManager.prepareForTinycastPasteboardMutation()
            }

            appIndex.start(settings: settings)
            clipboardCoordinator.applyEnabled()
            applyWindowCommandsPresence()
            folderCommandCoordinator.start()
            paletteCoordinator.onBeforeShow = { [weak self] in
                self?.clipboardManager.prepareForTinycastPasteboardMutation()
            }
            paletteCoordinator.onLauncherShown = { [weak self] in
                self?.folderCommandCoordinator.refreshIfStale()
            }
            Task { await appIndex.refresh() }
            Task { await emojiIndex.load(languages: Locale.preferredLanguages) }

            keyRemap.healthTicker = healthTicker
            hotKeys.modifierTapMonitor.healthTicker = healthTicker
            hotKeys.systemTap.healthTicker = healthTicker

            hotKeys.onTogglePalette = { [weak self] in
                self?.paletteCoordinator.togglePalette(mode: .launcher)
            }
            hotKeys.onOpenApp = { [weak self] bundleID in
                guard let self else { return }
                if let url = appIndex.installedApplication(bundleID: bundleID) {
                    AppLauncher.launch(url)
                } else {
                    aliases.removeKeys([bundleID])
                    hotKeys.removeAppBindings { $0 == bundleID }
                }
            }
            hotKeys.onRunCommand = { [weak self] id in self?.launcherCoordinator.runCommand(id) }
            hotKeys.onRunSystemAction = { [weak self] id in
                self?.systemActionCoordinator.runSystemAction(id: id)
            }
            hotKeys.onRunWindowCommand = { [weak self] id in
                self?.windowCommandCoordinator.runWindowCommand(id: id)
            }
            hotKeys.onRunFolderCommand = { [weak self] id in
                self?.folderCommandCoordinator.run(id: id)
            }
            appIndex.onScan = { [weak self] in
                guard let self else { return }
                appIndex.removeUninstalledAliases()
                hotKeys.removeAppBindings { appIndex.installedApplication(bundleID: $0) == nil }
                paletteCoordinator.prewarm()
                hasScannedApps = true
                launcherItemsDidLoad()
            }
            folderCommandCoordinator.onRead = { [weak self] in self?.launcherItemsDidLoad() }
            hotKeys.displayName = { [weak self] action in self?.hotKeyDisplayName(for: action) }
            hotKeys.allowsAction = { [weak self] action in
                guard let self, visibility.allowsHotKey(action) else { return false }
                switch action {
                case .command(let id): return appIndex.isCommandEnabled(id)
                case .windowCommand: return settings.windowManagementEnabled
                case .folderCommand(let id): return folderCommandCoordinator.name(of: id) != nil
                default: return true
                }
            }
            KeyShortcut.displayedHyperChord = { [settings] in
                settings.hyperIncludesShift.map(KeyShortcut.hyperChord(includesShift:))
            }
            SystemActionRunner.onAsyncFailure = { [weak self] id, failure in
                self?.systemActionCoordinator.presentSystemActionFailure(id: id, failure: failure)
            }
            hotKeys.start()
            keyRemap.start(settings: settings, systemTap: hotKeys.systemTap)
            dockReservationMonitor.start(observing: dockSampler)
            dockSampler.start()

            observeFeatureSwitches()

            // First launch binds no hotkey, so guide once; the marker is written at show-time.
            if !OnboardingState.hasOnboarded {
                OnboardingState.markShown()
                onboardingCoordinator.showOnboarding()
            }
        }
    }

    /// Clicking the Dock icon: raise whichever window is already open, else summon the launcher.
    func handleReopen() {
        if settingsCoordinator.focusExisting() { return }
        if onboardingCoordinator.focusExisting() { return }
        paletteCoordinator.showPalette(mode: .launcher)
    }

    /// The store-backed half of the conflict message; `HotKeyManager` names the catalogs itself.
    private func hotKeyDisplayName(for action: HotKeyAction) -> String? {
        switch action {
        case .app(let bundleID):
            return appIndex.apps.first { $0.kind == .application && $0.bundleID == bundleID }?.name
        case .folderCommand(let id):
            return folderCommandCoordinator.name(of: id)
        case .togglePalette, .command, .systemAction, .windowCommand:
            return nil
        }
    }

    func prepareForTermination() {
        settingsFile?.flush()
        launcherRanking.flushForTermination()
        keyRemap.prepareForTermination()
    }

    // MARK: - Feature switches

    private func observeFeatureSwitches() {
        track(
            {
                _ = $0.windowManagementEnabled
                _ = $0.windowManagementShowInLauncher
            }, reproject: { $0.applyWindowCommandsPresence() })
        track({ _ = $0.commandFolder }, reproject: { $0.folderCommandCoordinator.applyFolder() })
        track(
            { _ = $0.clipboardEnabled }, reproject: { $0.clipboardCoordinator.applyEnabled() })
        // Not a feature switch, but the same re-projection: a combo has the chord's ⇧ bit baked in.
        track({ _ = $0.hyperIncludesShift }, reproject: { $0.applyHyperChord() })
        // Settings panes did these on change; settings.json can change them with no pane open.
        track(
            { _ = $0.clipboardRetention },
            reproject: { $0.clipboardCoordinator.applyRetention($0.settings.clipboardRetention) })
    }

    /// Tinycast never sets `NSApp.appearance`, so this tracks macOS's own light and dark switch.
    private func observeEffectiveAppearance() {
        // Synchronous on main, so no row can cache a tile under the outgoing appearance's key.
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.initial]) { app, _ in
            MainActor.assumeIsolated { IconCache.setDarkSurface(app.effectiveAppearance.isDark) }
        }
    }

    /// Fires synchronously on main before the write lands, so the task re-arms and re-reads.
    private func track(
        _ reads: @escaping @Sendable @MainActor (AppSettings) -> Void,
        reproject: @escaping @Sendable @MainActor (AppCore) -> Void
    ) {
        withObservationTracking {
            reads(settings)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.track(reads, reproject: reproject)
                reproject(self)
            }
        }
    }

    /// Without a Hyper key the chord means nothing, so a literal ⌃⌥⌘ combo is left as recorded.
    private func applyHyperChord() {
        guard let includesShift = settings.hyperIncludesShift else { return }
        hotKeys.retargetHyperBindings(includesShift: includesShift)
    }

    private func applyWindowCommandsPresence() {
        windowMover.setEnabled(settings.windowManagementEnabled)
        let visible = settings.windowManagementEnabled && settings.windowManagementShowInLauncher
        appIndex.setWindowCommandsVisible(visible)
    }

    // MARK: - Settings file

    /// The file waits for both first reads, so its apps and folder commands have entries to match.
    private func launcherItemsDidLoad() {
        if let launcherSettingsFile {
            let issues = launcherSettingsFile.applyDiscovered()
            if !issues.isEmpty { settingsFileDidReport(issues) }
        } else if hasScannedApps, folderCommandCoordinator.hasRead {
            startSettingsFile()
        }
    }

    private func startSettingsFile() {
        guard settingsFile == nil else { return }
        let shortcuts = HotKeySettingsFile(hotKeys: hotKeys)
        let launcher = LauncherSettingsFile(
            appIndex: appIndex, aliases: aliases, visibility: visibility, shortcuts: shortcuts,
            folderCommandIDs: { [folderCommandCoordinator] in
                folderCommandCoordinator.entries.compactMap { FolderCommand.id(fromEntryID: $0.id) }
            })
        let file = SettingsFileRepository(
            fileURL: AppPaths.settingsFile(),
            bindings: SettingsFileSchema.bindings(
                settings: settings, shortcuts: shortcuts, launcher: launcher,
                pinnedEmoji: pinnedEmoji),
            commit: shortcuts.commit)
        file.onIssues = { [weak self] issues in self?.settingsFileDidReport(issues) }
        settingsFile = file
        launcherSettingsFile = launcher
        file.start()
    }

    /// Replaces the settings with another file's; what that file leaves out stays as it is.
    func importSettings(from url: URL) throws(SettingsFileIssue) {
        guard let data = try? Data(contentsOf: url) else { throw .unreadable }
        startSettingsFile()
        try settingsFile?.replace(with: data)
    }

    private func settingsFileDidReport(_ issues: [SettingsFileIssue]) {
        settingsFileIssues = issues
        guard let summary = SettingsFileIssue.summary(issues) else { return }
        showMessage(summary, tone: .danger)
    }

    // MARK: - Dialogs, routed here so `dialogs` stays the single owner

    func editClipboardText(_ text: String) async -> String? {
        await dialogs.editClipboardText(text)
    }

    func showNotice(title: String, message: String, symbol: String, tone: DialogTone) async {
        await dialogs.notice(title: title, message: message, symbol: symbol, tone: tone)
    }

    /// `tone` styles the glyph, `confirmRole` the button; separate on purpose.
    func confirm(
        title: String, message: String?, symbol: String?, confirmTitle: String,
        tone: DialogTone = .danger, confirmRole: DialogAction.Role = .destructive
    ) async -> Bool {
        await dialogs.confirm(
            title: title, message: message, symbol: symbol, tone: tone, confirmTitle: confirmTitle,
            confirmRole: confirmRole)
    }

    /// A question with more than two answers; the returned index is into `options`.
    func choose(
        title: String, message: String?, symbol: String?, options: [DialogAction],
        defaultIndex: Int, tone: DialogTone = .neutral
    ) async -> Int {
        await dialogs.choose(
            title: title, message: message, symbol: symbol, tone: tone, options: options,
            defaultIndex: defaultIndex)
    }

    /// A failure with one usable second option; `true` when the user takes it.
    func reportFailure(
        title: String, message: String, symbol: String, recovery: String?
    ) async
        -> Bool
    {
        await dialogs.reportFailure(
            title: title, message: message, symbol: symbol, recovery: recovery)
    }

    /// The transient success/info pill, so `messageHUD` stays single-owned alongside `dialogs`.
    func showMessage(_ message: String, tone: DialogTone = .success) {
        messageHUD.show(message: message, tone: tone)
    }
}
