import Foundation

/// What settings.json carries, written out so every new `AppSettingsKey` has to be considered.
enum SettingsFileCoverage {
    /// Each `AppSettingsKey` paired with the `SettingsFileKey` that mirrors it.
    static let mirrored: [AppSettingsKey: SettingsFileKey] = [
        .clipboardEnabled: .clipboardEnabled,
        .clipboardRetention: .clipboardRetention,
        .clipboardDefaultAction: .clipboardDefaultAction,
        .clipboardDisabledApps: .clipboardDisabledApps,
        .capsLockOverride: .capsLockOverride,
        .rightCommandOverride: .rightCommandOverride,
        .rightOptionOverride: .rightOptionOverride,
        .showInMenuBar: .showInMenuBar,
        .searchScopes: .searchScopes,
        .launcherShowsSuggestions: .launcherShowsSuggestions,
        .windowManagementEnabled: .windowManagementEnabled,
        .windowManagementShowInLauncher: .windowManagementShowInLauncher,
        .windowCenterWidth: .windowCenterWidth,
        .commandFolder: .commandFolder
    ]

    /// `SettingsFileKey` entries backed by stores other than `AppSettings`.
    static let externallySourced: [SettingsFileKey: String] = [
        .launcherShortcut: "Bound in HotKeyManager, not AppSettings.",
        .applicationsEnabled: "Bound in VisibilityStore, not AppSettings.",
        .applications: "Per-app aliases, visibility, and shortcuts in launcher stores.",
        .systemActionsEnabled: "Bound in VisibilityStore, not AppSettings.",
        .systemActions: "Per-action aliases, visibility, and shortcuts in launcher stores.",
        .builtInCommandsEnabled: "Bound in VisibilityStore, not AppSettings.",
        .builtInCommands: "Per-command aliases, visibility, and shortcuts in launcher stores.",
        .folderCommands: "Per-command aliases, visibility, and shortcuts in launcher stores.",
        .windowCommands: "Per-command aliases, visibility, and shortcuts in launcher stores.",
        .clipboardCommands: "Per-command aliases, visibility, and shortcuts in launcher stores.",
        .pinnedEmoji: "Kept in PinnedEmojiStore, not AppSettings."
    ]

    /// Keys kept out of settings.json on purpose, each with the reason it has to stay out.
    static let deliberatelyExcluded: [AppSettingsKey: String] = [
        .emojiGridColumns:
            "Emoji picker zoom is display-dependent UI state with no Settings pane."
    ]
}
