import SwiftUI

@MainActor
@Observable
final class AppSettings {
    @ObservationIgnored private let defaults = UserDefaults.standard
    private typealias Key = AppSettingsKey

    /// What `AppIndex` scans, in scan order; editing it re-indexes, being observed.
    var searchScopes: [String] {
        didSet { defaults.set(searchScopes, forKey: Key.searchScopes.rawValue) }
    }

    var launcherShowsSuggestions: Bool {
        didSet {
            defaults.set(launcherShowsSuggestions, forKey: Key.launcherShowsSuggestions.rawValue)
        }
    }

    /// Ships on, unlike every other feature switch: a launcher is expected to keep history.
    var clipboardEnabled: Bool {
        didSet { defaults.set(clipboardEnabled, forKey: Key.clipboardEnabled.rawValue) }
    }

    var clipboardRetention: ClipboardRetention {
        didSet {
            defaults.set(clipboardRetention.rawValue, forKey: Key.clipboardRetention.rawValue)
        }
    }

    /// Bundle IDs never recorded from; ordered, so the Settings list stays stable.
    var clipboardDisabledApps: [String] {
        didSet { defaults.set(clipboardDisabledApps, forKey: Key.clipboardDisabledApps.rawValue) }
    }

    /// What ↵ does on a clipboard entry; Paste takes the chord the chosen action leaves free.
    var clipboardDefaultAction: ClipboardDefaultAction {
        didSet {
            defaults.set(
                clipboardDefaultAction.rawValue, forKey: Key.clipboardDefaultAction.rawValue)
        }
    }

    var launchAtLogin: Bool {
        didSet { LaunchAtLogin.set(launchAtLogin) }
    }

    /// The launcher icon's visibility; dragging the icon out of the menu bar turns it off.
    var showInMenuBar: Bool {
        didSet { defaults.set(showInMenuBar, forKey: Key.showInMenuBar.rawValue) }
    }

    /// What each overridden key does; `KeyRemapManager` reacts via its observer.
    var capsLockOverride: CapsLockOverride {
        didSet { defaults.set(capsLockOverride.rawValue, forKey: Key.capsLockOverride.rawValue) }
    }

    /// Taking the role the other key holds hands that key this one's, so Hyper is never on both.
    var rightCommandOverride: ModifierOverride {
        didSet {
            defaults.set(
                rightCommandOverride.rawValue, forKey: Key.rightCommandOverride.rawValue)
            if rightCommandOverride.sharesRole(with: rightOptionOverride) {
                rightOptionOverride = oldValue
            }
        }
    }

    var rightOptionOverride: ModifierOverride {
        didSet {
            defaults.set(rightOptionOverride.rawValue, forKey: Key.rightOptionOverride.rawValue)
            if rightOptionOverride.sharesRole(with: rightCommandOverride) {
                rightCommandOverride = oldValue
            }
        }
    }

    /// The modifiers the Hyper key holds, `nil` while no key is Hyper.
    var hyperIncludesShift: Bool? {
        rightCommandOverride.hyperIncludesShift ?? rightOptionOverride.hyperIncludesShift
    }

    /// Off means fully off: no launcher entries, and a still-registered shortcut moves nothing.
    var windowManagementEnabled: Bool {
        didSet {
            defaults.set(windowManagementEnabled, forKey: Key.windowManagementEnabled.rawValue)
        }
    }

    var windowManagementShowInLauncher: Bool {
        didSet {
            defaults.set(
                windowManagementShowInLauncher,
                forKey: Key.windowManagementShowInLauncher.rawValue)
        }
    }

    /// Center's width as a percentage of the display; `WindowPlacementEngine` clamps it.
    var windowCenterWidth: Int {
        didSet { defaults.set(windowCenterWidth, forKey: Key.windowCenterWidth.rawValue) }
    }

    /// A `~`-abbreviated path, or empty for `~/.config/tinycast/commands`.
    var commandFolder: String {
        didSet { defaults.set(commandFolder, forKey: Key.commandFolder.rawValue) }
    }

    /// Persisted emoji picker zoom level; `EmojiGridColumns.default` until zoomed.
    var emojiGridColumns: EmojiGridColumns {
        didSet { defaults.set(emojiGridColumns.rawValue, forKey: Key.emojiGridColumns.rawValue) }
    }

    init() {
        // The only feature switch that defaults on, so absence has to outrank a stored `false`.
        clipboardEnabled =
            defaults.object(forKey: Key.clipboardEnabled.rawValue) == nil
            || defaults.bool(forKey: Key.clipboardEnabled.rawValue)
        // `integer(forKey:)` returns 0 when unset, which no case matches.
        clipboardRetention =
            ClipboardRetention(rawValue: defaults.integer(forKey: Key.clipboardRetention.rawValue))
            ?? .threeMonths
        // Password managers ship excluded, until the user first edits the list.
        clipboardDisabledApps =
            defaults.stringArray(forKey: Key.clipboardDisabledApps.rawValue)
            ?? [
                "com.apple.keychainaccess", "com.apple.Passwords",
                "com.1password.1password", "com.agilebits.onepassword7",
                "com.bitwarden.desktop", "org.keepassxc.keepassxc",
                "me.proton.pass", "com.dashlane.Dashlane",
                "com.lastpass.LastPass", "com.callpod.keeper.mac",
                "com.nordpass.macos", "in.sinew.Enpass-Desktop"
            ]
        clipboardDefaultAction =
            defaults.string(forKey: Key.clipboardDefaultAction.rawValue)
            .flatMap(ClipboardDefaultAction.init) ?? .paste
        launchAtLogin = LaunchAtLogin.isEnabled
        showInMenuBar =
            defaults.object(forKey: Key.showInMenuBar.rawValue) == nil
            || defaults.bool(forKey: Key.showInMenuBar.rawValue)
        capsLockOverride =
            defaults.string(forKey: Key.capsLockOverride.rawValue)
            .flatMap(CapsLockOverride.init) ?? .off
        rightCommandOverride =
            defaults.string(forKey: Key.rightCommandOverride.rawValue)
            .flatMap(ModifierOverride.init) ?? .off
        rightOptionOverride =
            defaults.string(forKey: Key.rightOptionOverride.rawValue)
            .flatMap(ModifierOverride.init) ?? .off
        // Unset seeds the defaults; a stored empty array is a deliberately cleared list.
        searchScopes =
            defaults.stringArray(forKey: Key.searchScopes.rawValue) ?? SearchScopes.defaults
        launcherShowsSuggestions =
            defaults.object(forKey: Key.launcherShowsSuggestions.rawValue) == nil
            || defaults.bool(forKey: Key.launcherShowsSuggestions.rawValue)
        windowManagementEnabled = defaults.bool(forKey: Key.windowManagementEnabled.rawValue)
        windowManagementShowInLauncher =
            defaults.object(forKey: Key.windowManagementShowInLauncher.rawValue) == nil
            || defaults.bool(forKey: Key.windowManagementShowInLauncher.rawValue)
        windowCenterWidth =
            defaults.object(forKey: Key.windowCenterWidth.rawValue) as? Int
            ?? WindowPlacementEngine.defaultCenterWidth
        commandFolder = defaults.string(forKey: Key.commandFolder.rawValue) ?? ""
        emojiGridColumns =
            EmojiGridColumns(rawValue: defaults.integer(forKey: Key.emojiGridColumns.rawValue))
            ?? .default
    }
}
