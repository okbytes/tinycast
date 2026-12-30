import Foundation

/// Every key settings.json holds, in the order the file lists them; the raw value is its path.
enum SettingsFileKey: String, CaseIterable, Sendable {
    // Spelled out, so renaming a case can never rename a key in someone's file.
    // First, because a `hyper+…` shortcut further down reads only once Hyper has a key.
    case capsLockOverride = "keyOverrides.capsLock"
    case rightCommandOverride = "keyOverrides.rightCommand"
    case rightOptionOverride = "keyOverrides.rightOption"
    case launcherShortcut = "general.launcherShortcut"
    case showInMenuBar = "general.showInMenuBar"
    case launcherShowsSuggestions = "search.showsSuggestions"
    case applicationsEnabled = "applications.enabled"
    case searchScopes = "applications.searchScopes"
    case applications = "applications.apps"
    case systemActionsEnabled = "systemActions.enabled"
    case systemActions = "systemActions.actions"
    case builtInCommandsEnabled = "commands.builtInEnabled"
    case builtInCommands = "commands.builtIn"
    case commandFolder = "commands.folder"
    case folderCommands = "commands.folderCommands"
    case windowManagementEnabled = "windowManagement.enabled"
    case windowManagementShowInLauncher = "windowManagement.showInLauncher"
    case windowCenterWidth = "windowManagement.centerWidthPercent"
    case windowCommands = "windowManagement.commands"
    case clipboardEnabled = "clipboard.enabled"
    case clipboardRetention = "clipboard.retentionDays"
    case clipboardDefaultAction = "clipboard.defaultAction"
    case clipboardDisabledApps = "clipboard.disabledApps"
    case clipboardCommands = "clipboard.commands"
    case pinnedEmoji = "emoji.pinned"

    /// The top-level object the key sits in.
    var section: String { String(rawValue.prefix { $0 != "." }) }

    /// The key's name inside its section.
    var name: String { String(rawValue.drop { $0 != "." }.dropFirst()) }

    /// Every section, in file order.
    static let sections: [String] = allCases.reduce(into: []) { sections, key in
        if sections.last != key.section { sections.append(key.section) }
    }
}
