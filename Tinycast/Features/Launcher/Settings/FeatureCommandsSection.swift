import SwiftUI

struct FeatureCommandsSection: View {
    let owner: SettingsTab
    let anchor: SettingsAnchor

    var body: some View {
        Section {
            ForEach(CommandCatalog.entries(ownedBy: owner)) { entry in
                LauncherItemRow(entry: entry)
            }
        } header: {
            SettingsSectionHeader(anchor)
        }
    }
}
