import Foundation

/// Launcher items in settings.json: each app, action and command with something set, as a record.
@MainActor
final class LauncherSettingsFile {
    private typealias Record = LauncherFileFormat.Record

    private struct Item {
        let name: String
        let preferenceKey: String
        let action: HotKeyAction?
    }

    /// A section whose items come and go, so a record can wait for one that isn't here yet.
    private struct Discovered {
        let noun: String
        let known: () -> Set<String>
        let item: (String) -> Item
        var applied: Set<String> = []
        var waiting: [String: Record] = [:]
    }

    private let appIndex: AppIndex
    private let aliases: AliasStore
    private let visibility: VisibilityStore
    private let shortcuts: HotKeySettingsFile
    private let folderCommandIDs: () -> [String]
    private var discovered: [SettingsFileKey: Discovered] = [:]

    init(
        appIndex: AppIndex, aliases: AliasStore, visibility: VisibilityStore,
        shortcuts: HotKeySettingsFile, folderCommandIDs: @escaping () -> [String]
    ) {
        self.appIndex = appIndex
        self.aliases = aliases
        self.visibility = visibility
        self.shortcuts = shortcuts
        self.folderCommandIDs = folderCommandIDs
    }

    func appsBinding(for key: SettingsFileKey) -> SettingsFileBinding {
        discoveredBinding(
            for: key,
            section: Discovered(
                noun: "app",
                known: { [appIndex, shortcuts] in
                    // A bound app outside the search scopes keeps its shortcut, so it counts too.
                    Set(appIndex.apps.lazy.filter { $0.kind == .application }.compactMap(\.bundleID))
                        .union(shortcuts.hotKeys.boundBundleIDs)
                },
                item: { Item(name: $0, preferenceKey: $0, action: .app(bundleID: $0)) }))
    }

    func folderCommandsBinding(for key: SettingsFileKey) -> SettingsFileBinding {
        discoveredBinding(
            for: key,
            section: Discovered(
                noun: "command",
                known: { [folderCommandIDs, shortcuts] in
                    Set(folderCommandIDs()).union(shortcuts.hotKeys.boundFolderCommandIDs)
                },
                item: { id in
                    Item(
                        name: id, preferenceKey: FolderCommand.entryID(for: id),
                        action: .folderCommand(id: id))
                }))
    }

    func windowCommandsBinding(for key: SettingsFileKey) -> SettingsFileBinding {
        let items = WindowCommandCatalog.all.map { command in
            Item(
                name: command.id.rawValue, preferenceKey: command.entryID,
                action: .windowCommand(id: command.id))
        }
        return catalogBinding(for: key, items: items, noun: "window command")
    }

    func systemActionsBinding(for key: SettingsFileKey) -> SettingsFileBinding {
        let items = SystemActionCatalog.all.map { action in
            Item(
                name: action.id.rawValue, preferenceKey: action.entryID,
                action: .systemAction(id: action.id))
        }
        return catalogBinding(for: key, items: items, noun: "system action")
    }

    /// The built-in commands `owner` lists; nil is the Commands pane's own.
    func commandsBinding(for key: SettingsFileKey, owner: SettingsTab?) -> SettingsFileBinding {
        let items = CommandID.allCases.filter { $0.owner == owner && !$0.isQueryDriven }.map { id in
            Item(
                name: String(id.rawValue.drop { $0 != ":" }.dropFirst()), preferenceKey: id.rawValue,
                action: id.hotKeyAction)
        }
        return catalogBinding(for: key, items: items, noun: "command")
    }

    func kindBinding(for key: SettingsFileKey, kind: AppEntry.Kind) -> SettingsFileBinding {
        SettingsFileBinding(
            key,
            read: { [visibility] in .bool(visibility.isKindEnabled(kind)) },
            write: { [visibility] json in
                guard let enabled = json.bool else { return [.invalidValue(key)] }
                visibility.setKindEnabled(enabled, for: kind)
                return []
            })
    }

    /// Applies each record that was waiting for an item the last scan or folder read found.
    func applyDiscovered() -> [SettingsFileIssue] {
        var issues: [SettingsFileIssue] = []
        for (key, section) in discovered where !section.waiting.isEmpty {
            let known = section.known()
            let ready = section.waiting.filter { known.contains($0.key) }
            guard !ready.isEmpty else { continue }
            discovered[key]?.applied.formUnion(ready.keys)
            discovered[key]?.waiting = section.waiting.filter { !known.contains($0.key) }
            let items = ready.keys.sorted().map(section.item)
            issues += apply(ready, to: items, noun: section.noun, key: key)
        }
        return issues + shortcuts.commit()
    }

    // MARK: - Bindings

    private func catalogBinding(
        for key: SettingsFileKey, items: [Item], noun: String
    ) -> SettingsFileBinding {
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
        return SettingsFileBinding(
            key,
            read: { [self] in LauncherFileFormat.json(customized(items)) },
            write: { [self] json in
                let spelling = shortcuts.spelling
                let read = LauncherFileFormat.records(from: json) { name in
                    byName[name].map { record(of: $0, spelling) } ?? Record()
                }
                guard let decoded = read else { return [.invalidValue(key)] }
                let unknown = decoded.records.keys.filter { byName[$0] == nil }.sorted().map {
                    SettingsFileIssue.invalidEntry(key, "no \(noun) in this section is called “\($0)”")
                }
                return decoded.problems.map { .invalidEntry(key, $0) } + unknown
                    + apply(decoded.records, to: items, noun: noun, key: key)
            })
    }

    private func discoveredBinding(
        for key: SettingsFileKey, section: Discovered
    ) -> SettingsFileBinding {
        discovered[key] = section
        return SettingsFileBinding(
            key,
            read: { [self] in
                let section = discovered[key] ?? section
                let live = customized(section.known().union(section.applied).map(section.item))
                let liveNames = Set(live.map(\.name))
                let held = section.waiting.filter { !liveNames.contains($0.key) }
                let records = live + held.map { (name: $0.key, record: $0.value) }
                return LauncherFileFormat.json(records.sorted { $0.name < $1.name })
            },
            write: { [self] json in
                let previous = discovered[key] ?? section
                let spelling = shortcuts.spelling
                let read = LauncherFileFormat.records(from: json) { name in
                    previous.waiting[name] ?? record(of: section.item(name), spelling)
                }
                guard let decoded = read else { return [.invalidValue(key)] }
                let known = section.known().union(previous.applied)
                let present = decoded.records.filter { known.contains($0.key) }
                discovered[key]?.applied = Set(present.keys)
                discovered[key]?.waiting = decoded.records.filter { !known.contains($0.key) }
                let live = customized(known.map(section.item)).map(\.name)
                let items = Set(live).union(present.keys).sorted().map(section.item)
                return decoded.problems.map { .invalidEntry(key, $0) }
                    + apply(present, to: items, noun: section.noun, key: key)
            })
    }

    // MARK: - Items

    private func record(of item: Item, _ spelling: HotKeySpelling) -> Record {
        Record(
            shortcut: item.action.flatMap { shortcuts.text(for: $0, spelling) },
            alias: aliases.alias(for: item.preferenceKey),
            showInLauncher: visibility.isItemVisible(key: item.preferenceKey))
    }

    private func customized(_ items: [Item]) -> [(name: String, record: Record)] {
        let spelling = shortcuts.spelling
        return items.compactMap { item in
            let record = self.record(of: item, spelling)
            return record.isEmpty ? nil : (item.name, record)
        }
    }

    /// An item the records leave out gets the empty one, so a line the file drops clears its row.
    private func apply(
        _ records: [String: Record], to items: [Item], noun: String, key: SettingsFileKey
    ) -> [SettingsFileIssue] {
        var issues: [SettingsFileIssue] = []
        var wanted: [HotKeySettingsFile.Wanted] = []
        for item in items {
            let record = records[item.name] ?? Record()
            aliases.setAlias(record.alias ?? "", for: item.preferenceKey)
            visibility.setItemVisible(record.showInLauncher, forKey: item.preferenceKey)
            let label = "\(noun) “\(item.name)”"
            if let action = item.action {
                wanted.append(HotKeySettingsFile.Wanted(action: action, text: record.shortcut, label: label))
            } else if record.shortcut != nil {
                issues.append(.invalidEntry(key, "\(label) can't have a shortcut"))
            }
        }
        return issues + shortcuts.apply(wanted, key: key)
    }
}
