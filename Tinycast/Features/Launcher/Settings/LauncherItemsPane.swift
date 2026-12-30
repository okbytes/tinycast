import SwiftUI

/// Which of a pane's items its lists show.
enum LauncherItemFilter: String, CaseIterable, Identifiable {
    case all, checked, customized

    var id: Self { self }

    var title: String {
        switch self {
        case .all: "All"
        case .checked: "Checked"
        case .customized: "Alias or Hotkey"
        }
    }

    var systemImage: String {
        switch self {
        case .all: "line.3.horizontal.decrease"
        case .checked: "checkmark.square"
        case .customized: "command"
        }
    }
}

/// The items a pane's sections share out between them.
struct LauncherItemsSelection {
    let entries: [AppEntry]
    /// A pane's own controls and its empty lists step aside, so matches start at the top.
    let isSearching: Bool
    let filter: LauncherItemFilter
}

/// A pane of launcher items: one search and one remembered filter over every list in it.
struct LauncherItemsPane<Content: View>: View {
    private let tab: SettingsTab
    private let kinds: Set<AppEntry.Kind>
    private let prompt: String
    private let content: (LauncherItemsSelection) -> Content

    @Environment(AppIndex.self) private var appIndex
    @Environment(VisibilityStore.self) private var visibility
    @Environment(AliasStore.self) private var aliases
    @Environment(HotKeyManager.self) private var hotKeys
    @Environment(SettingsNavigationState.self) private var navigation
    @AppStorage private var filter: LauncherItemFilter
    @State private var query = ""
    @State private var shownIDs: Set<AppEntry.ID> = []

    private struct Criteria: Equatable {
        let term: String
        let filter: LauncherItemFilter
        let items: [AppEntry.ID]
    }

    init(
        tab: SettingsTab, kinds: Set<AppEntry.Kind>, prompt: String, filterKey: String,
        @ViewBuilder content: @escaping (LauncherItemsSelection) -> Content
    ) {
        self.tab = tab
        self.kinds = kinds
        self.prompt = prompt
        self.content = content
        _filter = AppStorage(wrappedValue: .all, "settingsItemFilter." + filterKey)
    }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespaces)
        let items = appIndex.apps.filter { kinds.contains($0.kind) && $0.settingsOwner == nil }
        let shown = items.filter { shownIDs.contains($0.id) }
        Form {
            content(
                LauncherItemsSelection(entries: shown, isSearching: !term.isEmpty, filter: filter))
            if !term.isEmpty, shown.isEmpty { noMatches(for: term) }
        }
        .formStyle(.grouped)
        .settingsScrollTarget(tab)
        .releasesFocusOnOutsideClick()
        .safeAreaBar(edge: .top, spacing: 0) { bar }
        // Taken once per change, so a row edited out of the filter stays put while you edit it.
        .onChange(
            of: Criteria(term: term, filter: filter, items: items.map(\.id)), initial: true
        ) { _, criteria in
            shownIDs = ids(of: items, meeting: criteria)
        }
        // A Settings search result can land on a section this search has set aside.
        .onChange(of: navigation.scrollRequest) { _, request in
            if request?.target.tab == tab { query = "" }
        }
    }

    private var bar: some View {
        HStack(spacing: Theme.Spacing.md) {
            SettingsFilterField(prompt: prompt, query: $query)
            Picker("Filter", selection: $filter) {
                ForEach(LauncherItemFilter.allCases) { option in
                    Label(option.title, systemImage: option.systemImage).tag(option)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("Filter list")
        }
        .padding(.horizontal, Theme.Size.settingsFormInset)
        .padding(.vertical, Theme.Spacing.md)
    }

    private func noMatches(for term: String) -> some View {
        Section {
            HStack(spacing: Theme.Spacing.lg) {
                Text("No matches for “\(term)”.")
                    .foregroundStyle(.secondary)
                if filter != .all {
                    Button("Search All") { filter = .all }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func ids(of items: [AppEntry], meeting criteria: Criteria) -> Set<AppEntry.ID> {
        let matched = criteria.term.isEmpty ? nil : Set(appIndex.matches(criteria.term).map(\.id))
        return Set(
            items.lazy.filter { matched?.contains($0.id) != false && meets(criteria.filter, $0) }
                .map(\.id))
    }

    private func meets(_ filter: LauncherItemFilter, _ entry: AppEntry) -> Bool {
        switch filter {
        case .all: true
        case .checked: visibility.isItemVisible(entry)
        case .customized:
            aliases.alias(for: entry.preferenceKey) != nil
                || entry.hotKeyAction.flatMap(hotKeys.binding(for:)) != nil
        }
    }
}
