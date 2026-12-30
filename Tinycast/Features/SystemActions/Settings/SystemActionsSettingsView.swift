import SwiftUI

struct SystemActionsSettingsView: View {
    var body: some View {
        LauncherItemsPane(
            tab: .systemActions, kinds: [.systemAction], prompt: "Search system actions",
            filterKey: "systemActions"
        ) { items in
            if !items.isSearching {
                LauncherCategorySwitchSection(kind: .systemAction, anchor: .systemActionsSystemActions)
            }
            LauncherItemsSection(kind: .systemAction, anchor: .systemActionsSystemActions, items: items)
        }
    }
}
