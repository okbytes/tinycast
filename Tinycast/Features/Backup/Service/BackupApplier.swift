import Foundation

/// Staged bundle → live stores. Everything merges except Launcher Learning, which replaces.
@MainActor
enum BackupApplier {
    struct Summary: Sendable {
        var settings: SettingsBackup.ApplySummary?
        var setup: [String] = []
        var clipboard = 0
        var learning = 0
    }

    static func apply(
        _ categories: Set<BackupCategory>, from bundle: BackupBundle, to core: AppCore
    ) async -> Summary {
        var summary = Summary()
        if categories.contains(.configuration), let data = try? Data(contentsOf: bundle.settingsURL),
            let backup = try? SettingsBackup(json: data)
        {
            summary.settings = backup.apply(to: core)
            summary.setup = setupNotes(for: backup, core: core)
        }
        if categories.contains(.clipboard) {
            summary.clipboard = await importClipboard(bundle, into: core.clipboardStore)
            if summary.clipboard > 0 { core.clipboardStore.load() }
        }
        if categories.contains(.learning) {
            summary.learning = applyLearning(bundle, to: core)
        }
        return summary
    }

    private static func setupNotes(for backup: SettingsBackup, core: AppCore) -> [String] {
        var notes: [String] = []
        let settings = backup.settings
        let commands = backup.hotkeys?.commands ?? [:]
        func restored(_ id: CommandID) -> Bool {
            guard let binding = commands[id.rawValue] else { return false }
            return core.hotKeys.binding(for: .command(id)) == binding
        }
        let paste = restored(.searchEmoji) || settings?.clipboardEnabled == true
            || (core.settings.clipboardEnabled && (restored(.pasteSequentially) || restored(.clipboardHistory)))
        let windows = settings?.windowManagementEnabled == true
            || (core.settings.windowManagementEnabled && backup.hotkeys?.windowCommands?.isEmpty == false)
        if paste || windows {
            let features = paste && windows ? "paste and window commands" : (paste ? "paste" : "window commands")
            switch Permissions.appControlAccess() {
            case .notGranted: notes.append("Allow \(features) in Settings › Permissions.")
            case .limited: notes.append("Only selected apps allow \(features) on this Mac.")
            case .granted: break
            }
        }
        if restored(.openCamera), Permissions.cameraAccess() == .denied {
            notes.append("Allow camera access in System Settings to use Open Camera.")
        }
        let remaps = [settings?.hyperKey, settings?.mehKey].compactMap { $0 }.compactMap(HyperKeyPhysicalKey.init)
        if remaps.contains(where: { $0 != .none }), core.keyRemap.status != .active {
            notes.append("Check keyboard setup in Settings › General on this Mac.")
        }
        return notes
    }

    // MARK: - Parts

    /// Off-main and streamed: a restored history runs to hundreds of thousands of clips.
    private nonisolated static func importClipboard(
        _ bundle: BackupBundle, into store: ClipboardStore
    ) async -> Int {
        ClipboardStore.importStoredItems(
            inDatabaseAt: store.dbURL, adoptingImagesInto: store.imagesDir,
            bundle.clipboardItems().lazy.compactMap { staged($0, in: bundle) })
    }

    /// The row still points into staging; the store adopts the blob once it accepts the clip.
    private nonisolated static func staged(
        _ item: BackupClipboardItem, in bundle: BackupBundle
    ) -> ClipboardItem? {
        switch item.kind {
        case .text:
            guard let text = item.text else { return nil }
            return ClipboardItem(
                id: UUID(), kind: .text, text: text, imagePath: nil, createdAt: item.createdAt,
                sourceBundleID: item.sourceBundleID, pinnedAt: item.pinnedAt)
        case .image:
            guard let name = item.imageName, let url = bundle.clipboardImageURL(named: name) else {
                return nil
            }
            return ClipboardItem(
                id: UUID(), kind: .image, text: nil, imagePath: url.path,
                createdAt: item.createdAt, sourceBundleID: item.sourceBundleID,
                pinnedAt: item.pinnedAt)
        case .file:
            // A path from another Mac names nothing here, so the row is dropped rather than dead.
            guard let path = item.text, FileManager.default.fileExists(atPath: path) else {
                return nil
            }
            return ClipboardItem(
                id: UUID(), kind: .file, text: path, imagePath: nil, createdAt: item.createdAt,
                sourceBundleID: item.sourceBundleID, pinnedAt: item.pinnedAt)
        }
    }

    private static func applyLearning(_ bundle: BackupBundle, to core: AppCore) -> Int {
        var applied = 0
        if let visits = bundle.decodeLearning(.ranking, as: [String: LauncherVisit].self) {
            core.launcherRanking.replace(visits)
            applied += visits.count
        }
        if let records = bundle.decodeLearning(.emoji, as: [FrequentEmoji].self) {
            core.frequentEmoji.replace(records)
            applied += records.count
        }
        if let entries = bundle.decodeLearning(.calculator, as: [CalcHistoryEntry].self) {
            core.calcHistory.replace(entries)
            applied += entries.count
        }
        return applied
    }
}
