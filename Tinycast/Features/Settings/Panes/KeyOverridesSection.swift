import SwiftUI

/// What the built-in keyboard's spare keys do. See docs/features/key-remap.md.
struct KeyOverridesSection: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            LabeledContent {
                ModifierToggles(key: "Caps Lock", modifiers: $settings.capsLockOverride)
            } label: {
                SettingsRowTitle(.generalKeyOverrides, "Caps Lock")
                if !settings.capsLockOverride.isEmpty {
                    Text("Tap for Escape. Hold with H J K L for ← ↓ ↑ →.")
                }
            }
            LabeledContent {
                ModifierToggles(key: "Right Command", modifiers: $settings.rightCommandOverride)
            } label: {
                SettingsRowTitle(.generalKeyOverrides, "Right Command")
            }
            LabeledContent {
                ModifierToggles(key: "Right Option", modifiers: $settings.rightOptionOverride)
            } label: {
                SettingsRowTitle(.generalKeyOverrides, "Right Option")
            }
            if !settings.rightCommandOverride.isEmpty {
                TapConflictRow(keyName: "Right Command", action: core.hotKeys.tapAction(on: .rightCommand))
            }
            if !settings.rightOptionOverride.isEmpty {
                TapConflictRow(keyName: "Right Option", action: core.hotKeys.tapAction(on: .rightOption))
            }
            KeyRemapStatusRow(status: core.keyRemap.status)
        } header: {
            SettingsSectionHeader(.generalKeyOverrides)
        }
    }
}

/// The modifiers a key holds, one switch each; with none on, it is the key macOS knows.
private struct ModifierToggles: View {
    let key: String
    @Binding var modifiers: Set<KeyModifier>

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            ForEach(KeyModifier.allCases, id: \.self) { modifier in
                Toggle(isOn: isHeld(modifier)) {
                    Text(modifier.glyph).frame(width: Theme.Size.settingsRowIcon)
                }
                .help(modifier.rawValue.capitalized)
                .accessibilityLabel("\(key) holds \(modifier.rawValue.capitalized)")
            }
        }
        .toggleStyle(.button)
    }

    private func isHeld(_ modifier: KeyModifier) -> Binding<Bool> {
        Binding {
            modifiers.contains(modifier)
        } set: { isOn in
            if isOn { modifiers.insert(modifier) } else { modifiers.remove(modifier) }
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
