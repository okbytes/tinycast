import SwiftUI

struct CommandsSettingsView: View {
    var body: some View {
        LauncherItemsPane(
            tab: .commands, kinds: [.command, .folderCommand], prompt: "Search commands",
            filterKey: "commands"
        ) { items in
            if !items.isSearching {
                LauncherCategorySwitchSection(kind: .command, anchor: .commandsCommands)
            }
            LauncherItemsSection(kind: .command, anchor: .commandsCommands, items: items)
            if !items.isSearching { CommandFolderSection() }
            LauncherItemsSection(kind: .folderCommand, anchor: .commandsFolderCommands, items: items)
        }
    }
}
