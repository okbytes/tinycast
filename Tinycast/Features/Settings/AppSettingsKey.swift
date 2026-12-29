import Foundation

/// The UserDefaults keys `AppSettings` owns; `CaseIterable` so the backup harness enumerates them.
enum AppSettingsKey: String, CaseIterable {
    // Every raw value is spelled out so renaming a case can never rename a persisted key.
    case clipboardEnabled = "clipboardEnabled"
    case clipboardTextSearchEnabled = "clipboardTextSearchEnabled"
    case clipboardRetention = "clipboardRetentionDays"
    case clipboardDefaultAction = "clipboardDefaultAction"
    case clipboardDisabledApps = "clipboardDisabledApps"
    case hyperKey = "hyperKeyPhysicalKey"
    case hyperKeyIncludesShift = "hyperKeyIncludesShift"
    case hyperKeyQuickPress = "hyperKeyQuickPress"
    case mehKey = "mehKeyPhysicalKey"
    case showInMenuBar = "showInMenuBar"
    case popToRootTimeout = "popToRootTimeout"
    case escapeKeyBehavior = "escapeKeyBehavior"
    case calcNumberStyle = "calculatorNumberStyle"
    case searchScopes = "launcherSearchScopes"
    case launcherShowsSuggestions = "launcherShowsSuggestions"
    case rootSearchSensitivity = "rootSearchSensitivity"
    case autoSwitchInputSource = "autoSwitchInputSource"
    case windowManagementEnabled = "windowManagementEnabled"
    case windowManagementShowInLauncher = "windowManagementShowInLauncher"
    case windowHalfStart = "windowManagementHalfStart"
    case windowQuarterStart = "windowManagementQuarterStart"
    case windowCenterWidth = "windowManagementCenterWidth"
    case commandFolder = "commandFolder"
    case settingsFileEnabled = "settingsFileEnabled"
    case emojiGridColumns = "emojiGridColumns"
}
