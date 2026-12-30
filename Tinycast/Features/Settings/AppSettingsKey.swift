import Foundation

/// The UserDefaults keys `AppSettings` owns; `CaseIterable` so a harness enumerates them.
enum AppSettingsKey: String, CaseIterable {
    // Every raw value is spelled out so renaming a case can never rename a persisted key.
    case clipboardEnabled = "clipboardEnabled"
    case clipboardRetention = "clipboardRetentionDays"
    case clipboardDefaultAction = "clipboardDefaultAction"
    case clipboardDisabledApps = "clipboardDisabledApps"
    case capsLockOverride = "capsLockOverride"
    case rightCommandOverride = "rightCommandOverride"
    case rightOptionOverride = "rightOptionOverride"
    case showInMenuBar = "showInMenuBar"
    case searchScopes = "launcherSearchScopes"
    case launcherShowsSuggestions = "launcherShowsSuggestions"
    case windowManagementEnabled = "windowManagementEnabled"
    case windowManagementShowInLauncher = "windowManagementShowInLauncher"
    case windowCenterWidth = "windowManagementCenterWidth"
    case commandFolder = "commandFolder"
    case emojiGridColumns = "emojiGridColumns"
}
