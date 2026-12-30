import SwiftUI

struct ApplicationsSettingsView: View {
    var body: some View {
        LauncherItemsPane(
            tab: .applications, kinds: [.application], prompt: "Search applications",
            filterKey: "applications"
        ) { items in
            if !items.isSearching {
                LauncherCategorySwitchSection(kind: .application, anchor: .applicationsApplications)
                SearchScopesSection()
            }
            LauncherItemsSection(kind: .application, anchor: .applicationsApplications, items: items)
        }
    }
}
