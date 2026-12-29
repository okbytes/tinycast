import Foundation
import SQLite3

/// One search as it runs: what was typed, and what its operators and the menu came to.
struct ClipboardSearch: Equatable, Sendable {
    let typed: String
    let text: String
    let filter: ClipboardFilter
    let narrowing: ClipboardQuery.Narrowing

    /// The most unpinned rows any one query answers with, ordinary and OCR-only alike.
    static let limit = 200
    /// Trigram FTS cannot match fewer characters than it indexes.
    var isTooShortToIndex: Bool { text.count < 3 }
    /// The text as one quoted FTS phrase, so nothing in it reads as query syntax.
    var phrase: String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    /// Only an image or a file can hold recognized text.
    var reachesRecognizedText: Bool { !text.isEmpty && [.all, .image, .file].contains(filter) }
}

/// Clips found by the text recognized inside them, read off-main and kept for one search.
@MainActor
final class ClipboardTextSearch {
    private(set) var matches: [ClipboardItem] = []
    private var current: ClipboardSearch?
    private var isStale = false
    private var task: Task<Void, Never>?

    deinit { task?.cancel() }

    func reset() {
        task?.cancel()
        (task, current, matches, isStale) = (nil, nil, [], false)
    }

    /// The matches in hand stay up until the re-read lands, so a new copy never flickers them out.
    func markStale() {
        task?.cancel()
        task = nil
        isStale = current != nil
    }

    func refresh(from items: [ClipboardItem]) {
        guard !matches.isEmpty else { return }
        let live = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        matches = matches.map { live[$0.id] ?? $0 }
    }

    func removeAll(where isGone: (ClipboardItem) -> Bool) { matches.removeAll(where: isGone) }

    func run(
        _ search: ClipboardSearch, in database: URL, among items: @autoclosure () -> [ClipboardItem],
        onSettled: @escaping @MainActor () -> Void
    ) {
        guard current != search || isStale else { return }
        if current == search { markStale() } else { reset() }
        (current, isStale) = (search, false)
        let residentIDs = search.isTooShortToIndex ? Set(items().map(\.id)) : nil
        task = Task(priority: .userInitiated) { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                Self.read(search, in: database, residentIDs: residentIDs)
            }
            let matches = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            // Superseding a search always cancels its task, so an old answer stops here.
            guard !Task.isCancelled, let self else { return }
            self.matches = matches
            self.task = nil
            onSettled()
        }
    }

    nonisolated private static func read(
        _ search: ClipboardSearch, in url: URL, residentIDs: Set<UUID>?
    ) -> [ClipboardItem] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close_v2(db)
            return []
        }
        defer { sqlite3_close_v2(db) }
        sqlite3_exec(db, "PRAGMA cache_size=-2048", nil, nil, nil)
        sqlite3_progress_handler(db, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        let isShort = search.isTooShortToIndex
        var stmt: OpaquePointer?
        let sql = isShort ? recentSQL(search) : indexedSQL(search)
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        if !search.narrowing.isEmpty { ClipboardSQL.bind(search.narrowing, to: stmt) }
        if !isShort { sqlite3_bind_text(stmt, 1, search.phrase, -1, SQLITE_TRANSIENT) }
        var matches: [ClipboardItem] = []
        var unpinned = 0
        while !Task.isCancelled, sqlite3_step(stmt) == SQLITE_ROW {
            guard let item = ClipboardSQL.row(stmt) else { continue }
            if let residentIDs, !residentIDs.contains(item.id) { continue }
            if isShort || item.isPinned,
                ClipboardSQL.string(stmt, 7)?.localizedCaseInsensitiveContains(search.text) != true
            {
                continue
            }
            matches.append(item)
            if !item.isPinned { unpinned += 1 }
            if unpinned == ClipboardSearch.limit { break }
        }
        return Task.isCancelled ? [] : matches
    }

    nonisolated private static func eligible(_ search: ClipboardSearch) -> String {
        let kind = search.filter == .image ? "i.kind = 'image'" : search.filter == .file ? "i.kind = 'file'" : "1"
        return search.narrowing.isEmpty ? kind : "\(kind) AND \(ClipboardSQL.narrowing)"
    }

    /// Too short for the index, so it reads the pins and the resident window outright.
    nonisolated private static func recentSQL(_ search: ClipboardSearch) -> String {
        """
        SELECT \(ClipboardSQL.columns(of: "i")), t.text
        FROM item_text t JOIN items i ON i.id = t.item_id
        WHERE \(eligible(search)) AND (i.pinned_at IS NOT NULL OR i.rowid >= COALESCE(
          (SELECT rowid FROM items WHERE pinned_at IS NULL ORDER BY rowid DESC
           LIMIT 1 OFFSET \(ClipboardStore.memoryWindow - 1)), 0))
        ORDER BY i.pinned_at IS NULL, i.pinned_at, i.rowid DESC
        """
    }

    nonisolated private static func indexedSQL(_ search: ClipboardSearch) -> String {
        """
        SELECT * FROM (
          SELECT \(ClipboardSQL.columns(of: "i")), NULL AS recognized, i.rowid AS rid FROM items i
            WHERE i.pinned_at IS NULL AND i.rowid IN (
            SELECT i.rowid FROM item_text_fts f
              JOIN item_text t ON t.rowid = f.rowid JOIN items i ON i.id = t.item_id
            WHERE item_text_fts MATCH ?1 AND \(eligible(search))
            ORDER BY i.rowid DESC
            LIMIT \(ClipboardSearch.limit) + (SELECT COUNT(*) FROM items WHERE pinned_at IS NOT NULL)
          )
          UNION ALL
          SELECT \(ClipboardSQL.columns(of: "i")), t.text AS recognized, i.rowid AS rid
            FROM items i JOIN item_text t ON t.item_id = i.id
            WHERE i.pinned_at IS NOT NULL AND \(eligible(search))
        ) ORDER BY pinned_at IS NULL, pinned_at, rid DESC
        """
    }
}
