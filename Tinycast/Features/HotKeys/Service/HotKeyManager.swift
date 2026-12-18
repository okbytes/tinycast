import Foundation

/// Owns persistence, registration, conflicts and dispatch for every binding.
@MainActor
@Observable
final class HotKeyManager {
    var onTogglePalette: (() -> Void)?
    /// The launcher's own command funnel, so a shortcut and a palette row run the same thing.
    var onOpenApp: ((String) -> Void)?
    var onRunCommand: ((CommandID) -> Void)?
    var onRunSystemAction: ((SystemAction.ID) -> Void)?
    var onRunWindowCommand: ((WindowCommand.ID) -> Void)?
    var onRunFolderCommand: ((String) -> Void)?
    /// Names what only the stores know; the fixed catalogs resolve here. Set in `AppCore.start()`.
    var displayName: ((HotKeyAction) -> String?)?
    /// Whether the action's launcher category is switched on. Set in `AppCore.start()`.
    var allowsAction: ((HotKeyAction) -> Bool)?

    /// Recording suspends global dispatch.
    var recordingAction: HotKeyAction? {
        didSet {
            guard recordingAction != oldValue else { return }
            let recording = recordingAction != nil
            center.isPaused = recording
            modifierTapMonitor.isPaused = recording
            if let recordingAction {
                capture.start(action: recordingAction, hotKeys: self)
            } else {
                capture.stop()
            }
            updateOverrides()
        }
    }

    let modifierTapMonitor: ModifierTapMonitor
    let systemTap: SystemShortcutTap
    /// Live state of the open recorder, read by its callout.
    let capture = ShortcutCaptureSession()

    private let defaults: UserDefaults
    private let center: HotKeyCenter
    @ObservationIgnored private var liveCombos: [HotKeyAction: KeyShortcut] = [:]
    private var modifierTaps: [HotKeyBinding: HotKeyAction] = [:]
    /// Every binding, loaded once in `start()` and written through on change.
    private var bindings: [HotKeyAction: HotKeyBinding] = [:]
    /// Part of `AppIndex`'s cache key: a bound entry leaves the launcher's Suggestions.
    private(set) var revision = 0
    @ObservationIgnored private var candidateActionsCache: [HotKeyAction]?
    // Reused: the startup load decodes once per candidate action.
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()
    private let boundKey = "boundAppBundleIDs"
    private let boundFolderCommandKey = "boundFolderCommandIDs"

    init(
        defaults: UserDefaults = .standard, center: HotKeyCenter = HotKeyCenter(),
        monitor: ModifierTapMonitor = ModifierTapMonitor(), systemTap: SystemShortcutTap = SystemShortcutTap()
    ) {
        self.defaults = defaults
        self.center = center
        modifierTapMonitor = monitor
        self.systemTap = systemTap
    }

    func start() {
        for action in candidateActions { bindings[action] = storedBinding(for: action) }
        revision &+= 1

        modifierTapMonitor.onTrigger = { [weak self] binding in
            guard let self, let action = modifierTaps[binding] else { return }
            perform(action)
        }
        modifierTapMonitor.start()
        systemTap.onTrigger = { [weak self] shortcut, target in
            guard let self else { return }
            if target.recording {
                capture.captureReserved(shortcut, action: target.action, hotKeys: self)
            } else {
                modifierTapMonitor.cancelGesture()
                perform(target.action)
            }
        }
        center.isPaused = true
        observeAllowance()
        center.isPaused = false
    }

    /// Bundle IDs holding a per-app hotkey, so `start()` knows which records to load.
    var boundBundleIDs: [String] {
        defaults.stringArray(forKey: boundKey) ?? []
    }

    /// Pruned by `FolderCommandCoordinator` after a successful read, never here at launch.
    var boundFolderCommandIDs: [String] {
        defaults.stringArray(forKey: boundFolderCommandKey) ?? []
    }

    /// A deleted app takes its Settings row with it, so nothing else could ever clear its binding.
    func removeAppBindings(where isUninstalled: (String) -> Bool) {
        for bundleID in boundBundleIDs where isUninstalled(bundleID) {
            let action = HotKeyAction.app(bundleID: bundleID)
            if recordingAction == action { recordingAction = nil }
            setBinding(nil, for: action)
        }
    }

    func binding(for action: HotKeyAction) -> HotKeyBinding? { bindings[action] }

    private func storedBinding(for action: HotKeyAction) -> HotKeyBinding? {
        // The stored value is a JSON string; anything else reads as unbound.
        guard
            let json = defaults.string(forKey: action.defaultsKey),
            let data = json.data(using: .utf8)
        else { return nil }
        return try? decoder.decode(HotKeyBinding.self, from: data)
    }

    /// Persists or clears the binding and swaps live registration.
    func setBinding(_ binding: HotKeyBinding?, for action: HotKeyAction) {
        if let binding,
            let data = try? encoder.encode(binding),
            let json = String(data: data, encoding: .utf8)
        {
            bindings[action] = binding
            defaults.set(json, forKey: action.defaultsKey)
        } else {
            bindings[action] = nil
            defaults.removeObject(forKey: action.defaultsKey)
        }
        revision &+= 1

        switch action {
        case .app(let bundleID):
            indexBundleID(bundleID, bound: binding != nil)
        case .folderCommand(let id):
            indexFolderCommand(id, bound: binding != nil)
        case .togglePalette, .command, .systemAction, .windowCommand:
            break
        }
        candidateActionsCache = nil
        applyAllowance()
    }

    /// Include Shift redefines the chord, and a stored combo has the old one baked in.
    func retargetHyperBindings(includesShift: Bool) {
        for action in candidateActions {
            guard case .combo(let shortcut) = bindings[action] else { continue }
            let retargeted = shortcut.retargetingHyper(includesShift: includesShift)
            guard retargeted != shortcut else { continue }
            let binding = HotKeyBinding.combo(retargeted)
            // Skip a collision rather than clobber it: the second registration would fail silently.
            guard conflictOwner(of: binding, excluding: action) == nil else { continue }
            setBinding(binding, for: action)
        }
    }

    /// What else holds `binding`, or nil; a sided modifier overlaps its generic double tap.
    func conflictOwner(of binding: HotKeyBinding, excluding action: HotKeyAction) -> String? {
        for candidate in candidateActions where candidate != action {
            guard let other = self.binding(for: candidate) else { continue }
            if binding.conflicts(with: other) { return displayName(of: candidate) }
        }
        return nil
    }

    /// Every action that could hold a binding: the search space for conflicts and the map.
    private var candidateActions: [HotKeyAction] {
        if let candidateActionsCache { return candidateActionsCache }
        var actions = HotKeyAction.builtInActions
        actions += boundBundleIDs.map { .app(bundleID: $0) }
        actions += boundFolderCommandIDs.map { .folderCommand(id: $0) }
        actions += SystemAction.ID.allCases.map { .systemAction(id: $0) }
        actions += WindowCommand.ID.allCases.map { .windowCommand(id: $0) }
        candidateActionsCache = actions
        return actions
    }

    private func displayName(of action: HotKeyAction) -> String {
        switch action {
        case .togglePalette:
            return "App Launcher"
        case .command(let id):
            return id.name
        case .app(let bundleID):
            return displayName?(action) ?? bundleID
        case .systemAction(let id):
            return SystemActionCatalog.action(id: id).name
        case .windowCommand(let id):
            return WindowCommandCatalog.command(id: id)?.name ?? "Window Command"
        case .folderCommand(let id):
            return displayName?(action) ?? FolderCommand.displayName(forFile: id)
        }
    }

    func remappedKeyConflict(_ key: HyperKeyPhysicalKey) -> String? {
        guard let modifier = ModifierKey(rawValue: key.rawValue) else { return nil }
        for (binding, action) in modifierTaps {
            if binding == .modifier(modifier) || binding == .doubleModifier(modifier) {
                return "\(key.title) also triggers \(displayName(of: action)). "
                    + "That shortcut will only work on an external keyboard."
            }
        }
        return nil
    }

    func recordingConflict(_ binding: HotKeyBinding, for action: HotKeyAction) -> ShortcutCaptureSession.Conflict? {
        if let owner = conflictOwner(of: binding, excluding: action) { return .blocked(binding, owner) }
        guard let shortcut = binding.shortcut else { return nil }
        if center.reservedShortcuts.contains(shortcut) { return .system(shortcut) }
        return center.carbonConflict(shortcut).map { .blocked(binding, $0) }
    }

    func registrationFailure(for action: HotKeyAction) -> String? {
        if let error = center.failures[action.defaultsKey] { return error }
        if case .systemOverride(let shortcut) = binding(for: action),
            systemTap.targets[shortcut]?.action == action, systemTap.unavailable
        {
            if shortcut == .emojiAndSymbols, systemTap.helperActive() {
                return "Built-in keyboard only. Allow Accessibility to use external keyboards."
            }
            return "System shortcut unavailable. Check Accessibility in System Settings."
        }
        if let binding = binding(for: action), binding.usesModifierTapMonitor,
            modifierTaps[binding] == action, modifierTapMonitor.needsAccessibility
        {
            return "Modifier listener unavailable. Check Input Monitoring in System Settings."
        }
        return nil
    }

    private func observeAllowance() {
        withObservationTracking {
            for action in bindings.keys { _ = allowsAction?(action) }
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeAllowance() }
        }
        applyAllowance()
    }

    private func applyAllowance() {
        let allowed = bindings.filter { allowsAction?($0.key) ?? true }
        let combos = allowed.compactMapValues { $0.overridesSystemShortcut ? nil : $0.shortcut }
        for (action, old) in liveCombos where combos[action] != old {
            center.unregister(id: action.defaultsKey)
        }
        for (action, shortcut) in combos where liveCombos[action] != shortcut {
            center.register(id: action.defaultsKey, shortcut: shortcut) { [weak self] in
                self?.perform(action)
            }
        }
        liveCombos = combos
        updateOverrides()
        var taps: [HotKeyBinding: HotKeyAction] = [:]
        for (action, binding) in allowed where binding.usesModifierTapMonitor { taps[binding] = action }
        if taps != modifierTaps {
            modifierTaps = taps
            modifierTapMonitor.update(bound: Set(taps.keys))
        }
    }

    private func updateOverrides() {
        var targets: [KeyShortcut: SystemShortcutTap.Target] = [:]
        if let recordingAction {
            for shortcut in center.reservedShortcuts {
                targets[shortcut] = .init(action: recordingAction, recording: true)
            }
        } else {
            for (action, binding) in bindings {
                guard case .systemOverride(let shortcut) = binding, allowsAction?(action) ?? true else { continue }
                targets[shortcut] = .init(action: action, recording: false)
            }
        }
        systemTap.update(targets)
    }

    private func perform(_ action: HotKeyAction) {
        // The category switch, the way each feature switch already guards its own funnel.
        guard allowsAction?(action) ?? true else { return }
        switch action {
        case .togglePalette: onTogglePalette?()
        case .command(let id): onRunCommand?(id)
        case .app(let bundleID): onOpenApp?(bundleID)
        case .systemAction(let id): onRunSystemAction?(id)
        case .windowCommand(let id): onRunWindowCommand?(id)
        case .folderCommand(let id): onRunFolderCommand?(id)
        }
    }

    // MARK: - Bound-ID indexes

    private func indexBundleID(_ bundleID: String, bound: Bool) {
        var ids = Set(boundBundleIDs)
        if bound { ids.insert(bundleID) } else { ids.remove(bundleID) }
        defaults.set(Array(ids), forKey: boundKey)
    }

    private func indexFolderCommand(_ id: String, bound: Bool) {
        var ids = Set(boundFolderCommandIDs)
        if bound { ids.insert(id) } else { ids.remove(id) }
        defaults.set(ids.sorted(), forKey: boundFolderCommandKey)
    }
}
