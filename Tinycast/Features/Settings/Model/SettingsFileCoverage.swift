import Foundation

/// What settings.json carries, written out so every new `AppSettingsKey` has to be considered.
enum SettingsFileCoverage {
    /// Each `AppSettingsKey` paired with the `SettingsFileKey` that mirrors it.
    static let mirrored: [AppSettingsKey: SettingsFileKey] = [
        .clipboardEnabled: .clipboardEnabled,
        .clipboardRetention: .clipboardRetention,
        .clipboardDefaultAction: .clipboardDefaultAction,
        .clipboardDisabledApps: .clipboardDisabledApps,
        .hyperKey: .hyperKey,
        .hyperKeyIncludesShift: .hyperKeyIncludesShift,
        .hyperKeyQuickPress: .hyperKeyQuickPress,
        .mehKey: .mehKey,
        .showInMenuBar: .showInMenuBar,
        .popToRootTimeout: .popToRootTimeout,
        .escapeKeyBehavior: .escapeKeyBehavior,
        .calcNumberStyle: .calcNumberStyle,
        .searchScopes: .searchScopes,
        .launcherShowsSuggestions: .launcherShowsSuggestions,
        .rootSearchSensitivity: .rootSearchSensitivity,
        .autoSwitchInputSource: .autoSwitchInputSource,
        .windowManagementEnabled: .windowManagementEnabled,
        .windowManagementShowInLauncher: .windowManagementShowInLauncher,
        .windowHalfStart: .windowHalfStart,
        .windowQuarterStart: .windowQuarterStart,
        .windowCenterWidth: .windowCenterWidth,
        .commandFolder: .commandFolder,
        .calendarSpan: .calendarSpan,
        .menuBarEvents: .menuBarEvents,
        .calendarMenuBarDisplay: .calendarMenuBarDisplay,
        .menuBarLinkedEventsOnly: .menuBarLinkedEventsOnly,
        .calendarMenuBarHidesWhenEmpty: .calendarMenuBarHidesWhenEmpty,
        .calendarShowTaskCountInMenuBar: .calendarShowTaskCountInMenuBar,
        .hideCurrentEvent: .hideCurrentEvent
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
        .windowShortcuts: "Window-command shortcuts in HotKeyManager.",
        .windowAliases: "Window-command aliases in AliasStore.",
        .clipboardCommands: "Clipboard command aliases, visibility, and shortcuts in launcher stores."
    ]

    /// Keys kept out of settings.json on purpose, each with the reason it has to stay out.
    static let deliberatelyExcluded: [AppSettingsKey: String] = [
        .clipboardTextSearchEnabled:
            "Background OCR is an opt-in processing choice; a file must not switch it on.",
        .calendarEnabled:
            "Doubles as consent to read your calendar; a file must not grant calendar access.",
        .settingsFileEnabled:
            "Enables syncing from settings.json; the file itself must never toggle its own sync."
    ]
}
