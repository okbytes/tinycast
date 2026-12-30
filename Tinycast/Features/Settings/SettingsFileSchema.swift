import Foundation

/// Where each settings.json key lives; exhaustive, so a new key fails to build until it is bound.
@MainActor
enum SettingsFileSchema {
    static func bindings(
        settings: AppSettings, shortcuts: HotKeySettingsFile, launcher: LauncherSettingsFile,
        pinnedEmoji: PinnedEmojiStore
    ) -> [SettingsFileBinding] {
        SettingsFileKey.allCases.map { key in
            binding(
                for: key, settings: settings, shortcuts: shortcuts, launcher: launcher,
                pinnedEmoji: pinnedEmoji)
        }
    }

    private static func binding(
        for key: SettingsFileKey, settings: AppSettings, shortcuts: HotKeySettingsFile,
        launcher: LauncherSettingsFile, pinnedEmoji: PinnedEmojiStore
    ) -> SettingsFileBinding {
        func bind<Root: AnyObject, Value: SettingsFileValue>(
            _ root: Root, _ path: ReferenceWritableKeyPath<Root, Value>,
            accept: @escaping (Value) -> Value? = { $0 }
        ) -> SettingsFileBinding {
            SettingsFileBinding(key, root, path, accept: accept)
        }

        switch key {
        case .capsLockOverride: return bind(settings, \.capsLockOverride)
        case .rightCommandOverride: return bind(settings, \.rightCommandOverride)
        case .rightOptionOverride: return bind(settings, \.rightOptionOverride)
        case .launcherShortcut:
            return shortcuts.binding(for: key, action: .togglePalette, name: "App Launcher")
        case .showInMenuBar: return bind(settings, \.showInMenuBar)
        case .launcherShowsSuggestions: return bind(settings, \.launcherShowsSuggestions)
        case .applicationsEnabled: return launcher.kindBinding(for: key, kind: .application)
        case .searchScopes: return bind(settings, \.searchScopes) { SearchScopes.normalize($0) }
        case .applications: return launcher.appsBinding(for: key)
        case .systemActionsEnabled: return launcher.kindBinding(for: key, kind: .systemAction)
        case .systemActions: return launcher.systemActionsBinding(for: key)
        case .builtInCommandsEnabled: return launcher.kindBinding(for: key, kind: .command)
        case .builtInCommands: return launcher.commandsBinding(for: key, owner: nil)
        case .commandFolder: return bind(settings, \.commandFolder)
        case .folderCommands: return launcher.folderCommandsBinding(for: key)
        case .windowManagementEnabled: return bind(settings, \.windowManagementEnabled)
        case .windowCenterWidth:
            return bind(settings, \.windowCenterWidth) {
                WindowPlacementEngine.centerWidthRange.contains($0) ? $0 : nil
            }
        case .windowCommands: return launcher.windowCommandsBinding(for: key)
        case .clipboardEnabled: return bind(settings, \.clipboardEnabled)
        case .clipboardRetention: return bind(settings, \.clipboardRetention)
        case .clipboardDisabledApps: return bind(settings, \.clipboardDisabledApps)
        case .clipboardCommands: return launcher.commandsBinding(for: key, owner: .clipboard)
        case .pinnedEmoji:
            return SettingsFileBinding(
                key, read: { pinnedEmoji.glyphs.settingsJSON },
                write: { json in
                    guard let glyphs = [String](settingsJSON: json) else { return [.invalidValue(key)] }
                    if glyphs != pinnedEmoji.glyphs { pinnedEmoji.replace(glyphs) }
                    return []
                })
        }
    }
}

/// The modifiers a key override holds, spelled as a shortcut's are; none is `null`.
extension Set: SettingsFileValue where Element == KeyModifier {
    init?(settingsJSON: SettingsFileJSON) {
        guard let text = String?(settingsJSON: settingsJSON),
            let modifiers = HotKeySpelling.modifiers(from: text ?? "")
        else { return nil }
        self = modifiers
    }

    var settingsJSON: SettingsFileJSON {
        isEmpty ? .null : HotKeySpelling.text(for: self).settingsJSON
    }
}

extension ClipboardRetention: SettingsFileToken {
    var settingsToken: SettingsFileJSON {
        switch self {
        case .day: 1
        case .week: 7
        case .month: 30
        case .threeMonths: 90
        case .sixMonths: 180
        case .year: 365
        case .forever: "forever"
        }
    }
}
