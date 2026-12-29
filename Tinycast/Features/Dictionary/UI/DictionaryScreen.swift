import SwiftUI

/// The search field is the term; the entry fills the palette instead of competing with a list.
struct DictionaryScreen: PaletteScreen {
    let host: PaletteHost

    private var session: DictionarySession { core.dictionary }

    private var term: String { vm.query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The page on screen: it stays up while the next term resolves, and ↵ acts on what is shown.
    private var entry: DictionaryEntry? { session.lookup?.entry }

    /// The one entry, so the footer and ⌘K act on it exactly as on a selected row.
    var rows: [DictionaryEntry] { entry.map { [$0] } ?? [] }

    var primaryActionTitle: String { "Copy Definition" }

    func actions(at selection: Int) -> PopoverMenuContent? {
        guard let entry else { return nil }
        return PopoverMenuContent(
            header: entry.term,
            items: [
                PopoverMenuItem(title: "Copy Definition", systemImage: "doc.on.doc", shortcut: "↵") {
                    core.dictionaryCoordinator.copy(entry)
                },
                PopoverMenuItem(title: "Open in Dictionary", systemImage: "book", shortcut: "⌘↵") {
                    core.dictionaryCoordinator.openInDictionary(entry)
                }
            ])
    }

    func activate(at selection: Int) {
        guard let entry else { return }
        core.dictionaryCoordinator.copy(entry)
    }

    func secondary(at selection: Int) -> Bool {
        guard let entry else { return false }
        core.dictionaryCoordinator.openInDictionary(entry)
        return true
    }

    func body(selection: Int) -> AnyView {
        AnyView(
            content
                .onChange(of: vm.query, initial: true) { session.lookUp(vm.query) }
                .onDisappear { session.reset() })
    }

    @ViewBuilder
    private var content: some View {
        if term.isEmpty {
            EmptyResults(text: "Type a word to define")
        } else if let entry {
            DictionaryEntryView(entry: entry)
        } else if session.lookup?.term == term {
            EmptyResults(text: "No definition found")
        } else {
            Color.clear
        }
    }
}
