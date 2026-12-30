import SwiftUI

struct GeneralSettingsView: View {
    var body: some View {
        Form {
            LauncherSection()
            SearchSection()
            KeyOverridesSection()
            PermissionsSection()
            SettingsFileSection()
        }
        .formStyle(.grouped)
        .settingsScrollTarget(.general)
    }
}

private struct LauncherSection: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section {
            SettingsRow(title: "App Launcher", anchor: .generalLauncher) {
                ShortcutRecorder(action: .togglePalette, isQuiet: false)
            }
            Toggle(isOn: $settings.launchAtLogin) {
                SettingsRowTitle(.generalLauncher, "Launch at login")
            }
            Toggle(isOn: $settings.showInMenuBar) {
                SettingsRowTitle(.generalLauncher, "Show in menu bar")
            }
        } header: {
            SettingsSectionHeader(.generalLauncher)
        }
    }
}

private struct SearchSection: View {
    @Environment(AppCore.self) private var core
    @Environment(AppSettings.self) private var settings
    @State private var confirmingClear = false

    var body: some View {
        @Bindable var settings = settings
        Section {
            Toggle(isOn: $settings.launcherShowsSuggestions) {
                SettingsRowTitle(.generalSearch, "Show suggestions")
                Text("What you open most, before you type.")
            }
            LabeledContent {
                Button("Clear…", role: .destructive) { confirmingClear = true }
                    .disabled(core.launcherRanking.isEmpty)
                    .confirmationDialog(
                        "Clear learned ranking?", isPresented: $confirmingClear,
                        titleVisibility: .visible
                    ) {
                        Button("Clear Ranking", role: .destructive) { core.launcherRanking.resetAll() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("Tinycast learns your order again as you pick results.")
                    }
            } label: {
                SettingsRowTitle(.generalSearch, "Learned ranking")
            }
        } header: {
            SettingsSectionHeader(.generalSearch)
        }
    }
}
