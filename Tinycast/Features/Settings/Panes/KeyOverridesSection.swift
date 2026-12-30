import SwiftUI

/// What the built-in keyboard's spare keys do. See docs/features/key-remap.md.
struct KeyOverridesSection: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            Picker(selection: $settings.capsLockOverride) {
                ForEach(CapsLockOverride.allCases) { Text($0.title).tag($0) }
            } label: {
                SettingsRowTitle(.generalKeyOverrides, "Caps Lock")
                Text("Tap for Escape. Hold with H J K L for ← ↓ ↑ →.")
            }
            Picker(selection: $settings.rightCommandOverride) {
                ForEach(ModifierOverride.allCases) { Text($0.title).tag($0) }
            } label: {
                SettingsRowTitle(.generalKeyOverrides, "Right Command")
            }
            Picker(selection: $settings.rightOptionOverride) {
                ForEach(ModifierOverride.allCases) { Text($0.title).tag($0) }
            } label: {
                SettingsRowTitle(.generalKeyOverrides, "Right Option")
            }
            if settings.rightCommandOverride != .off {
                TapConflictRow(keyName: "Right Command", action: core.hotKeys.tapAction(on: .rightCommand))
            }
            if settings.rightOptionOverride != .off {
                TapConflictRow(keyName: "Right Option", action: core.hotKeys.tapAction(on: .rightOption))
            }
            KeyRemapStatusRow(status: core.keyRemap.status)
        } header: {
            SettingsSectionHeader(.generalKeyOverrides)
        }
    }
}

extension CapsLockOverride {
    fileprivate var title: String {
        switch self {
        case .off: "Off"
        case .control: "Escape + Control (⌃)"
        case .option: "Escape + Option (⌥)"
        case .command: "Escape + Command (⌘)"
        }
    }
}

extension ModifierOverride {
    fileprivate var title: String {
        switch self {
        case .off: "Off"
        case .hyperWithShift: "Hyper with Shift (⌃⌥⇧⌘)"
        case .hyper: "Hyper (⌃⌥⌘)"
        case .meh: "Meh (⌃⌥⇧)"
        }
    }
}

/// An override swallows the key's own taps, so a shortcut bound to one needs saying.
private struct TapConflictRow: View {
    let keyName: String
    let action: String?

    var body: some View {
        if let action {
            Text("\(keyName) alone also runs \(action), which now needs an external keyboard.")
                .foregroundStyle(.orange)
        }
    }
}

/// What still stands between an override and a working one, with the button that fixes it.
private struct KeyRemapStatusRow: View {
    let status: KeyRemapManager.Status
    @Environment(\.openURL) private var openURL

    private struct Problem {
        let message: String
        var action: String?
        var fix: (@MainActor @Sendable () -> Void)?
    }

    var body: some View {
        if let problem {
            HStack(alignment: .center, spacing: Theme.Spacing.lg) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                    .frame(width: Theme.Size.settingsRowIcon)
                Text(problem.message)
                    .foregroundStyle(.orange)
                Spacer(minLength: Theme.Spacing.lg)
                if let action = problem.action, let fix = problem.fix {
                    Button(action, action: fix)
                }
            }
        }
    }

    private var problem: Problem? {
        let getDriver: @MainActor @Sendable () -> Void = { [openURL] in
            openURL(KeyRemapManager.driverDownloadURL)
        }
        switch status {
        case .off, .starting, .active:
            return nil
        case .driverMissing:
            return Problem(
                message: "Remapping needs the Karabiner virtual keyboard driver.",
                action: "Get Driver…", fix: getDriver)
        case .driverUnsupported:
            return Problem(
                message: "This version of the keyboard driver isn't supported.",
                action: "Get Driver…", fix: getDriver)
        case .helperUnreachable:
            return Problem(
                message: "Tinycast can't reach its keyboard helper. It needs a build signed with a team ID.")
        case .noBuiltInKeyboard:
            return Problem(message: "This Mac has no built-in keyboard to remap.")
        case .keyboardInUse:
            return Problem(message: "Another app, such as Karabiner-Elements, is holding the keyboard.")
        case .needsApproval:
            return Problem(
                message: "Allow Tinycast's keyboard helper to run.",
                action: "Open Login Items…", fix: KeyRemapManager.openLoginItemsSettings)
        case .driverNotRunning:
            return Problem(
                message: "The keyboard driver isn't running. Allow it under Driver Extensions.",
                action: "Open Settings…", fix: KeyRemapManager.openLoginItemsSettings)
        case .needsInputMonitoring:
            return Problem(
                message: "Add Tinycast's keyboard helper under Input Monitoring.",
                action: "Show Helper…", fix: KeyRemapManager.showHelperInInputMonitoring)
        }
    }
}
