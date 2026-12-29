import CryptoKit
import Foundation
import OSLog
import SQLite3

// Spelled as the C macro in sqlite3.h, which isn't imported into Swift.
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct ClipboardItem: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case text, image, file }

    let id: UUID
    let kind: Kind
    /// The copied text, or for a `.file` entry the absolute path — which is what FTS indexes.
    let text: String?
    /// Absolute path on disk; only files under `imagesDir` are ours to delete.
    let imagePath: String?
    let createdAt: Date
    /// Bundle ID of the app frontmost when the copy was captured (see `ClipboardManager.poll`).
    let sourceBundleID: String?
    /// When the entry was pinned; pins lead the list and are exempt from pruning.
    let pinnedAt: Date?

    var isPinned: Bool { pinnedAt != nil }

    /// The referenced path, so no call site re-derives a file entry's meaning from `text`.
    var filePath: String? { kind == .file ? text : nil }

    /// What Paste as Plain Text writes: the text, or a file's path in place of the file.
    var plainText: String? { kind == .image ? nil : text }

    /// Whether Copy Text (⇧⌘T) applies: a captured image, or an image file copied in Finder.
    var offersTextExtraction: Bool {
        switch kind {
        case .image: return imagePath != nil
        case .file: return filePath.map { ClipboardFileKind.of(path: $0) == .image } ?? false
        case .text: return false
        }
    }

    init(text: String, sourceBundleID: String?) {
        self.init(
            id: UUID(), kind: .text, text: text, imagePath: nil, createdAt: Date(),
            sourceBundleID: sourceBundleID)
    }

    init(imagePath: String, createdAt: Date = Date(), sourceBundleID: String?) {
        self.init(
            id: UUID(), kind: .image, text: nil, imagePath: imagePath, createdAt: createdAt,
            sourceBundleID: sourceBundleID)
    }

    /// Referenced where it lies: `imagePath` stays nil, keeping an unowned file from `deleteBlob`.
    init(filePath: String, createdAt: Date = Date(), sourceBundleID: String?) {
        self.init(
            id: UUID(), kind: .file, text: filePath, imagePath: nil, createdAt: createdAt,
            sourceBundleID: sourceBundleID)
    }

    init(
        id: UUID, kind: Kind, text: String?, imagePath: String?, createdAt: Date,
        sourceBundleID: String?, pinnedAt: Date? = nil
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.imagePath = imagePath
        self.createdAt = createdAt
        self.sourceBundleID = sourceBundleID
        self.pinnedAt = pinnedAt
    }

    /// Copy with the fields the store rewrites; the pin is always stated outright.
    func with(
        createdAt: Date? = nil, sourceBundleID: String? = nil, pinnedAt: Date?
    ) -> ClipboardItem {
        ClipboardItem(
            id: id, kind: kind, text: text, imagePath: imagePath,
            createdAt: createdAt ?? self.createdAt,
            sourceBundleID: sourceBundleID ?? self.sourceBundleID, pinnedAt: pinnedAt)
    }

    /// Case-insensitive substring match: how the store filters without FTS.
    func matches(_ query: String) -> Bool {
        text?.localizedCaseInsensitiveContains(query) ?? false
    }
}

/// Retention in days; `forever` is -1, so an unset key (0) falls through to the default.
enum ClipboardRetention: Int, CaseIterable, Identifiable, Sendable {
    case day = 1
    case week = 7
    case month = 30
    case threeMonths = 90
    case sixMonths = 180
    case year = 365
    case forever = -1

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .day: return "1 Day"
        case .week: return "1 Week"
        case .month: return "1 Month"
        case .threeMonths: return "3 Months"
        case .sixMonths: return "6 Months"
        case .year: return "1 Year"
        case .forever: return "Forever"
        }
    }

    var maxAge: TimeInterval {
        self == .forever ? .greatestFiniteMagnitude : TimeInterval(rawValue) * 86_400
    }
}

/// What ↵ does on a clipboard entry; Paste takes the chord the chosen action leaves free.
enum ClipboardDefaultAction: String, CaseIterable, Identifiable, Sendable {
    case paste
    case copy
    case pastePlainText

    var id: String { rawValue }

    var title: String {
        switch self {
        case .paste: return "Paste"
        case .copy: return "Copy to Clipboard"
        case .pastePlainText: return "Paste as Plain Text"
        }
    }

    /// What `chord` runs on `item` with this as the default; nil when it has no text to paste.
    func action(for chord: ClipboardChord, on item: ClipboardItem) -> Self? {
        let hasPlainText = item.plainText != nil
        // An image has no text, so a plain-text default pastes it as it is.
        let resolved: Self = self == .pastePlainText && !hasPlainText ? .paste : self
        let action: Self =
            switch chord {
            case .return: resolved
            case resolved.ownChord: .paste
            case .command: .copy
            case .controlCommand: .pastePlainText
            }
        return action == .pastePlainText && !hasPlainText ? nil : action
    }

    /// The chord an action answers while Paste is the default.
    private var ownChord: ClipboardChord {
        switch self {
        case .paste: .return
        case .copy: .command
        case .pastePlainText: .controlCommand
        }
    }
}

/// The ↵ chords a default reorders; ⌥↵ always pastes, so it is not one of them.
enum ClipboardChord: CaseIterable, Sendable {
    case `return`
    case command
    case controlCommand

    var label: String {
        switch self {
        case .return: "↵"
        case .command: "⌘↵"
        case .controlCommand: "⌃⌘↵"
        }
    }
}

/// SQLite-backed clipboard history. See docs/features/clipboard.md#store.
@MainActor
@Observable
final class ClipboardStore {
    enum UpdateError: Error { case tooLong, writeFailed }

    /// Newest-first with pins in place, every pin resident. docs/features/clipboard.md
    private(set) var items: [ClipboardItem] = [] {
        didSet {
            if !textSearchMatches.isEmpty {
                let current = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
                textSearchMatches = textSearchMatches.map { current[$0.id] ?? $0 }
            }
            invalidateSearch(preservingMatches: true)
            onItemsChanged?()
        }
    }
    @ObservationIgnored var onItemsChanged: (() -> Void)?
    @ObservationIgnored var onSearchResultsChanged: ((String, [ClipboardItem], [ClipboardItem]) -> Void)?
    /// A sentence to show the reader when SQLite refuses; whatever it refused did not happen.
    @ObservationIgnored var onPersistenceFailure: ((String) -> Void)? {
        didSet {
            guard let onPersistenceFailure, let notice = undeliveredNotice else { return }
            undeliveredNotice = nil
            onPersistenceFailure(notice)
        }
    }
    /// `init` can set a damaged file aside before anyone is listening, so the news waits here.
    @ObservationIgnored private var undeliveredNotice: String?
    /// Every copy retries a failing write, so the reader hears of it once until one succeeds.
    @ObservationIgnored private var hasReportedCaptureFailure = false
    /// Rotated whenever the history is replaced, so a helper's late answer lands on nothing.
    @ObservationIgnored private(set) var extractionGeneration = UUID()
    @ObservationIgnored private(set) var captureGeneration = UUID()
    /// The only thing a view observes for search freshness; `items` cannot speak for OCR.
    private var searchRevision = 0
    @ObservationIgnored private(set) var textSearchEnabled = false
    @ObservationIgnored private var textSearchActive = true
    @ObservationIgnored private var textSearchTask: Task<Void, Never>?
    @ObservationIgnored private var textSearchNeedsRefresh = false
    @ObservationIgnored private var textSearch: ResolvedSearch?
    @ObservationIgnored private var textSearchRequest: UUID?
    @ObservationIgnored private var textSearchMatches: [ClipboardItem] = []

    var maxAge: TimeInterval = ClipboardRetention.threeMonths.maxAge
    /// What unpinned images and formatting may hold on disk before the oldest of them go.
    var maxStorageBytes: Int64 = defaultMaxStorageBytes
    nonisolated static let defaultMaxStorageBytes: Int64 = 512 * 1024 * 1024
    /// Never under the bytes the cap counts; nil until the next prune takes a fresh reading.
    @ObservationIgnored private var storageBound: Int64?

    /// Names the app behind a bundle ID for `from:`; wired at launch, being nothing SQLite knows.
    @ObservationIgnored var appName: (String) -> String? = { _ in nil } {
        didSet {
            invalidateSearch(preservingMatches: true)
            searchRevision += 1
        }
    }
    /// What `today` and `yesterday` are measured from.
    @ObservationIgnored var clock: () -> (now: Date, calendar: Calendar) = { (Date(), .current) }

    /// One search as it runs: what was typed, and what its operators and the menu came to.
    private struct ResolvedSearch: Equatable, Sendable {
        let typed: String
        let text: String
        let filter: ClipboardFilter
        let narrowing: ClipboardQuery.Narrowing
    }

    /// One-entry memo so repeated renders reuse the FTS result; cleared when `items` changes.
    @ObservationIgnored private var searchCache:
        (query: String, filter: ClipboardFilter, day: Date?, result: [ClipboardItem])?
    /// Same memo for the empty query, so the pinned split runs once per mutation.
    @ObservationIgnored private var orderedCache: [ClipboardItem]?

    /// UTF-16 units, the one length a string bridged from the pasteboard knows without a walk.
    nonisolated static let maxTextLength = 32_000
    nonisolated static func fits(_ text: String) -> Bool { text.utf16.count <= maxTextLength }
    /// The most RTF or HTML one clip keeps, each on its own.
    nonisolated static let maxRichBytes = 256 * 1024

    nonisolated private static let memoryWindow = 1000
    /// The most unpinned rows any one query answers with, ordinary and OCR-only alike.
    nonisolated private static let searchLimit = 200
    /// Long enough to outlast another connection's commit, short enough for the main thread.
    private static let busyTimeout: Int32 = 250
    private static let logger = Logger(subsystem: "com.tinycast.app", category: "clipboard")

    nonisolated private static let insertSQL = """
        INSERT INTO items(id, kind, text, image_path, created_at, source_app, pinned_at)
        VALUES(?,?,?,?,?,?,?)
        """

    private static let schema = """
        CREATE TABLE IF NOT EXISTS items(
          id TEXT NOT NULL UNIQUE,
          kind TEXT NOT NULL,
          text TEXT,
          image_path TEXT,
          created_at REAL NOT NULL,
          source_app TEXT,
          pinned_at REAL
        );
        CREATE INDEX IF NOT EXISTS items_created_at ON items(created_at);
        CREATE INDEX IF NOT EXISTS items_pinned_at ON items(pinned_at) WHERE pinned_at IS NOT NULL;
        CREATE INDEX IF NOT EXISTS idx_items_source_app ON items(source_app)
          WHERE source_app IS NOT NULL;
        CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
          text, content='items', content_rowid='rowid', tokenize='trigram'
        );
        CREATE TRIGGER IF NOT EXISTS items_ai AFTER INSERT ON items BEGIN
          INSERT INTO items_fts(rowid, text) VALUES(new.rowid, new.text);
        END;
        CREATE TRIGGER IF NOT EXISTS items_ad AFTER DELETE ON items BEGIN
          INSERT INTO items_fts(items_fts, rowid, text) VALUES('delete', old.rowid, old.text);
        END;
        CREATE TRIGGER IF NOT EXISTS items_au AFTER UPDATE OF rowid, text ON items BEGIN
          INSERT INTO items_fts(items_fts, rowid, text) VALUES('delete', old.rowid, old.text);
          INSERT INTO items_fts(rowid, text) VALUES(new.rowid, new.text);
        END;
        """

    /// Beside `items` and never on `ClipboardItem`, so no blob is resident with the window.
    private static let sidecarSchema = """
        CREATE TABLE IF NOT EXISTS item_rich(item_id TEXT NOT NULL UNIQUE, rtf BLOB, html BLOB);
        CREATE TRIGGER IF NOT EXISTS items_rich_ad AFTER DELETE ON items BEGIN
          DELETE FROM item_rich WHERE item_id = old.id;
        END;
        CREATE TRIGGER IF NOT EXISTS items_rich_au AFTER UPDATE OF text ON items
          WHEN old.text IS NOT new.text BEGIN
          DELETE FROM item_rich WHERE item_id = old.id;
        END;
        CREATE TABLE IF NOT EXISTS item_hash(item_id TEXT NOT NULL UNIQUE, sha256 TEXT NOT NULL);
        CREATE INDEX IF NOT EXISTS idx_item_hash_sha256 ON item_hash(sha256);
        CREATE TRIGGER IF NOT EXISTS items_hash_ad AFTER DELETE ON items BEGIN
          DELETE FROM item_hash WHERE item_id = old.id;
        END;
        """

    /// Finds a repeated copy without a table scan; a prefix, so the text is not stored twice.
    private static let textPrefixIndex = """
        CREATE INDEX IF NOT EXISTS items_text_prefix ON items(substr(text, 1, 64)) WHERE kind = 'text'
        """

    private static let extractionSchema = """
        CREATE TABLE IF NOT EXISTS item_text(
          item_id TEXT NOT NULL UNIQUE, text TEXT NOT NULL
        );
        CREATE VIRTUAL TABLE IF NOT EXISTS item_text_fts USING fts5(
          text, content='item_text', content_rowid='rowid', tokenize='trigram'
        );
        CREATE TRIGGER IF NOT EXISTS item_text_ai AFTER INSERT ON item_text BEGIN
          INSERT INTO item_text_fts(rowid, text) VALUES(new.rowid, new.text);
        END;
        CREATE TRIGGER IF NOT EXISTS item_text_ad AFTER DELETE ON item_text BEGIN
          INSERT INTO item_text_fts(item_text_fts, rowid, text)
            VALUES('delete', old.rowid, old.text);
        END;
        CREATE TRIGGER IF NOT EXISTS items_extract_ad AFTER DELETE ON items BEGIN
          DELETE FROM item_text WHERE item_id = old.id;
        END;
        CREATE TABLE IF NOT EXISTS item_text_failures(
          item_id TEXT NOT NULL UNIQUE, attempts INTEGER NOT NULL, retry_at REAL NOT NULL
        );
        CREATE TRIGGER IF NOT EXISTS items_extract_failure_ad AFTER DELETE ON items BEGIN
          DELETE FROM item_text_failures WHERE item_id = old.id;
        END;
        CREATE INDEX IF NOT EXISTS items_extract_candidates ON items(kind)
          WHERE kind IN ('image', 'file');
        """

    /// Internal, not private: a backup names both to stream the table and adopt its blobs.
    let imagesDir: URL
    let dbURL: URL
    @ObservationIgnored private var db: OpaquePointer?
    @ObservationIgnored private var insertStmt: OpaquePointer?
    @ObservationIgnored private var loadStmt: OpaquePointer?
    @ObservationIgnored private var windowFloorStmt: OpaquePointer?
    @ObservationIgnored private var searchStmt: OpaquePointer?
    @ObservationIgnored private var deleteByIDStmt: OpaquePointer?
    @ObservationIgnored private var pinStmt: OpaquePointer?
    @ObservationIgnored private var deleteStaleStmt: OpaquePointer?

    /// `directory` defaults to the per-channel store; the harness passes a throwaway one.
    init(directory: URL? = nil) {
        let base = directory ?? Self.defaultDirectory
        imagesDir = base.appendingPathComponent("images", isDirectory: true)
        dbURL = base.appendingPathComponent("clipboard.sqlite3")
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        chmod(imagesDir.path, 0o700)
        open()
    }

    /// Idempotent, and the retry: a file that was only busy or unreadable is still there to open.
    func open() {
        guard db == nil else { return }
        var status = openDatabase()
        if Self.isDamage(status) {
            closeDatabase()
            Self.logger.error("Setting aside an unusable clipboard database, SQLite \(status)")
            if setDamagedFilesAside() {
                status = openDatabase()
                if status == SQLITE_OK { announceFreshStart() }
            }
        }
        guard status != SQLITE_OK else { return }
        closeDatabase()
        report("Couldn’t open clipboard history. New copies, except images, will last until you quit.", status)
    }

    /// `ERROR` is a schema this build cannot prepare, which no retry will ever change.
    private static func isDamage(_ status: Int32) -> Bool {
        [SQLITE_CORRUPT, SQLITE_NOTADB, SQLITE_ERROR].contains(status & 0xff)
    }

    /// Suffixes stay last, so SQLite can still open the set. False means a file would not move.
    private func setDamagedFilesAside() -> Bool {
        let damaged = dbURL.path + ".damaged"
        for suffix in ["", "-wal", "-shm"] {
            if rename(dbURL.path + suffix, damaged + suffix) == 0 { continue }
            guard errno == ENOENT else { return false }
            // An older quarantine's log must not be replayed into this database.
            unlink(damaged + suffix)
        }
        return true
    }

    private func announceFreshStart() {
        let notice = "Clipboard history was damaged, so Tinycast set it aside and started a new one."
        if let onPersistenceFailure { onPersistenceFailure(notice) } else { undeliveredNotice = notice }
    }

    /// `isRoutine` marks the writes every copy repeats, as against one the reader asked for.
    private func report(_ message: String, _ status: Int32? = nil, isRoutine: Bool = false) {
        let status = status ?? sqlite3_extended_errcode(db)
        Self.logger.error("\(message, privacy: .public) SQLite \(status)")
        if isRoutine {
            guard !hasReportedCaptureFailure else { return }
            hasReportedCaptureFailure = true
        }
        onPersistenceFailure?(message)
    }

    /// Every accessor is statement-guarded, so a closed store answers as an empty history.
    func close() {
        setTextSearchEnabled(false)
        extractionGeneration = UUID()
        captureGeneration = UUID()
        closeDatabase()
        items = []
    }

    /// Application Support, not Caches: a history the OS may reclaim is not a history.
    private static var defaultDirectory: URL {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.tinycast.app"
        return FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(bundleID, isDirectory: true)
    }

    // Isolated so teardown may touch the main-actor pointers; the release is already on main.
    isolated deinit {
        textSearchTask?.cancel()
        closeDatabase()
    }

    func load() {
        invalidateSearch()
        extractionGeneration = UUID()
        storageBound = nil
        guard let stmt = loadStmt else { return }
        sqlite3_bind_int64(stmt, 1, windowFloor())
        var loaded: [ClipboardItem] = []
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            if let item = Self.row(stmt) { loaded.append(item) }
            status = sqlite3_step(stmt)
        }
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        if status != SQLITE_DONE { report("Couldn’t read all of clipboard history.", status) }
        items = loaded
        ImageDerivative.removeOrphans(in: imagesDir)
        // Age passes while the app isn't running; insert-time pruning alone can't catch that.
        enforceLimits()
    }

    /// Called on load and when the retention setting changes.
    func enforceLimits() {
        prune()
    }

    /// The floor rowid `loadStmt` reads from; 0 means no floor, so load everything.
    private func windowFloor() -> sqlite3_int64 {
        guard let stmt = windowFloorStmt else { return 0 }
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        sqlite3_bind_int(stmt, 1, Int32(Self.memoryWindow - 1))
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : 0
    }

    /// Text already in history leads it again; its formatting is replaced only by newer.
    func addText(_ text: String, sourceBundleID: String?, rtf: Data? = nil, html: Data? = nil) {
        let bytes = (rtf?.count ?? 0) + (html?.count ?? 0)
        let existing = storedText(text)
        let item = existing ?? ClipboardItem(text: text, sourceBundleID: sourceBundleID)
        let storeRich = { bytes == 0 || self.setRich(rtf: rtf, html: html, of: item) }
        if existing != nil {
            recapture(item, from: sourceBundleID, adding: bytes, alongside: storeRich)
        } else {
            insert([item], adding: bytes, alongside: storeRich)
        }
    }

    /// Read when pasting: a thousand resident clips must not each hold their markup.
    func richContent(for item: ClipboardItem) -> (rtf: Data?, html: Data?)? {
        guard item.kind == .text, db != nil,
            let stmt = prepare("SELECT rtf, html FROM item_rich WHERE item_id = ?1")
        else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return (Self.columnData(stmt, 0), Self.columnData(stmt, 1))
    }

    /// One row per file, in one transaction and one publication however many were copied.
    func addFiles(_ paths: [String], sourceBundleID: String?) {
        // Only a single file can be a ⌘C repeat; a batch is a new copy whatever it holds.
        if paths.count == 1, items.first?.kind == .file, items.first?.text == paths[0] { return }
        insert(paths.map { ClipboardItem(filePath: $0, sourceBundleID: sourceBundleID) })
    }

    @discardableResult
    func addImage(_ data: Data, sourceBundleID: String?, capture: UUID) -> Task<Void, Never>? {
        guard capture == captureGeneration else { return nil }
        // No row could ever name the file, so nothing would delete it.
        guard db != nil else {
            report("Couldn’t save that image to clipboard history.", SQLITE_CANTOPEN, isRoutine: true)
            return nil
        }
        let url = imagesDir.appendingPathComponent(UUID().uuidString + ".png")
        let item = ClipboardItem(imagePath: url.path, sourceBundleID: sourceBundleID)
        // Hashing and writing are multi-MB work; only the rows are read and written on main.
        return Task.detached(priority: .utility) { [weak self] in
            let sha256 = Self.sha256(of: data)
            guard await self?.needsBlob(sha256, from: sourceBundleID, capture: capture) == true,
                (try? data.write(to: url, options: .atomic)) != nil
            else { return }
            chmod(url.path, 0o600)
            guard let self else { return Self.removeBlob(atPath: url.path) }
            await self.insertCapture(item, sha256: sha256, bytes: data.count, from: capture)
        }
    }

    /// False once a clip holding these pixels has led the history again, or the history has gone.
    private func needsBlob(_ sha256: String, from sourceBundleID: String?, capture: UUID) -> Bool {
        guard capture == captureGeneration else { return false }
        guard let existing = Self.storedImage(sha256: sha256, in: db) else { return true }
        recapture(existing, from: sourceBundleID)
        return false
    }

    private func insertCapture(
        _ item: ClipboardItem, sha256: String, bytes: Int, from capture: UUID
    ) {
        // Without a row nothing else can ever reach the blob, so it goes the same way.
        guard capture == captureGeneration,
            insert([item], adding: bytes, alongside: { self.setHash(sha256, of: item) })
        else { return deleteBlob(item) }
    }

    /// Bulk-insert from an import: original timestamps, external image paths, deduped.
    @discardableResult
    func importEntries(_ entries: [ClipboardItem]) -> Int {
        // Oldest first so newest ends up with the highest rowid (load orders by rowid DESC).
        let inserted = Self.importStoredItems(
            inDatabaseAt: dbURL, entries.sorted { $0.createdAt < $1.createdAt })
        load()
        return inserted
    }

    /// Move an item to the top; pasting or copying it from the palette re-recencies it.
    func promote(_ item: ClipboardItem) {
        // A pinned row holds its place, so re-recencying it would rewrite for no change.
        guard items.first?.id != item.id, let live = live(item), !live.isPinned else { return }
        guard !reinsert(live.with(createdAt: Date(), pinnedAt: nil)) else { return }
        report("Couldn’t update clipboard history.", isRoutine: true)
    }

    func togglePinned(_ item: ClipboardItem) {
        if item.isPinned { unpin(item) } else { pin(item) }
    }

    func updateText(_ text: String, of item: ClipboardItem) throws(UpdateError) -> ClipboardItem? {
        guard item.kind == .text, !text.utf8.contains(0),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        guard Self.fits(text) else { throw .tooLong }
        guard let stmt = prepare("UPDATE items SET text = ?1 WHERE id = ?2 AND kind = 'text'") else {
            throw .writeFailed
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, text, Int32(text.utf8.count), SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, item.id.uuidString, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw .writeFailed }
        guard sqlite3_changes(db) > 0 else { return nil }
        let index = items.firstIndex { $0.id == item.id }
        let current = index.map { items[$0] } ?? item
        let edited = ClipboardItem(
            id: current.id, kind: .text, text: text, imagePath: nil, createdAt: current.createdAt,
            sourceBundleID: current.sourceBundleID, pinnedAt: current.pinnedAt)
        if let index {
            items[index] = edited
        } else {
            // An FTS hit past the memory window: only the memo still holds the old text.
            invalidateSearch()
            searchRevision += 1
        }
        return edited
    }

    func remove(_ item: ClipboardItem) {
        guard db == nil || deleteRow(item.id) else { return report("Couldn’t delete that entry.") }
        textSearchMatches.removeAll { $0.id == item.id }
        items.removeAll { $0.id == item.id }
        deleteBlob(item)
    }

    /// A pin is a deliberate keep, so it outlives the bulk clear; `remove` is the way to drop one.
    func clearAll() {
        var blobs = items.filter { !$0.isPinned }.compactMap(\.imagePath).filter(owns)
        if db != nil {
            // RETURNING names the deleted blobs in the same pass, so no separate SELECT is needed.
            let stmt = prepare("DELETE FROM items WHERE pinned_at IS NULL RETURNING image_path")
            let deleted = stmt.flatMap(blobsDeleted(by:))
            sqlite3_finalize(stmt)
            guard let deleted else { return report("Couldn’t clear clipboard history.") }
            blobs = deleted
        }
        invalidateSearch()
        extractionGeneration = UUID()
        captureGeneration = UUID()
        Self.removeBlobs(blobs)
        // Every pinned row is resident however old, so the window stays whole without a reload.
        items = items.filter(\.isPinned)
        // This session's copies are gone, but the saved ones sit in a file that never opened.
        if db == nil { report("Couldn’t clear the saved clipboard history.", SQLITE_CANTOPEN) }
    }

    @discardableResult
    func setTextSearchEnabled(_ enabled: Bool) -> Bool {
        guard enabled != textSearchEnabled else { return true }
        if enabled {
            guard let db, sqlite3_exec(db, Self.extractionSchema, nil, nil, nil) == SQLITE_OK else {
                return false
            }
            sqlite3_exec(db, "DELETE FROM item_text_failures", nil, nil, nil)
            sqlite3_exec(db, "DELETE FROM item_text WHERE text = ''", nil, nil, nil)
        }
        textSearchEnabled = enabled
        extractionGeneration = UUID()
        invalidateSearch()
        searchRevision += 1
        return true
    }

    func nextExtractionItem(now: Date = Date()) -> ClipboardItem? {
        guard textSearchEnabled else { return nil }
        guard
            let stmt = prepare(
                """
                SELECT id, kind, text, image_path, created_at, source_app, pinned_at
                FROM items WHERE kind IN ('image', 'file')
                  AND id NOT IN (SELECT item_id FROM item_text)
                  AND id NOT IN (SELECT item_id FROM item_text_failures
                    WHERE attempts >= 3 OR retry_at > ?1)
                ORDER BY rowid DESC LIMIT 1
                """)
        else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
        return sqlite3_step(stmt) == SQLITE_ROW ? Self.row(stmt) : nil
    }

    var nextExtractionRetry: Date? {
        guard textSearchEnabled,
            let stmt = prepare(
                "SELECT MIN(retry_at) FROM item_text_failures WHERE attempts < 3")
        else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, sqlite3_column_type(stmt, 0) != SQLITE_NULL else {
            return nil
        }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
    }

    func recordExtractionFailure(for item: ClipboardItem, generation: UUID, retryAt: Date) {
        guard textSearchEnabled, generation == extractionGeneration,
            let stmt = prepare(
                """
                INSERT INTO item_text_failures(item_id, attempts, retry_at)
                SELECT id, 1, ?2 FROM items WHERE id = ?1
                ON CONFLICT(item_id) DO UPDATE SET attempts = attempts + 1, retry_at = excluded.retry_at
                """)
        else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_double(stmt, 2, retryAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    /// Selects the row rather than naming it, so an item deleted mid-recognition stays deleted.
    @discardableResult
    func setExtractedText(_ text: String, for item: ClipboardItem, generation: UUID) -> Bool {
        guard textSearchEnabled, generation == extractionGeneration,
            let stmt = prepare(
                """
                INSERT OR IGNORE INTO item_text(item_id, text)
                SELECT id, ?2 FROM items WHERE id = ?1 AND kind IN ('image', 'file')
                """)
        else { return false }
        sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, text, -1, SQLITE_TRANSIENT)
        let stored = sqlite3_step(stmt) == SQLITE_DONE && sqlite3_changes(db) > 0
        sqlite3_finalize(stmt)
        guard stored else { return false }
        if let stmt = prepare("DELETE FROM item_text_failures WHERE item_id = ?1") {
            sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
        invalidateSearch(preservingMatches: true)
        searchRevision += 1
        return true
    }

    func ownsImage(of item: ClipboardItem) -> Bool {
        item.imagePath.map(owns) ?? false
    }

    func imageURL(for item: ClipboardItem) -> URL? {
        guard let path = item.imagePath else { return nil }
        return URL(filePath: path, directoryHint: .inferFromPath)
    }

    func fileURL(for item: ClipboardItem) -> URL? {
        guard let path = item.filePath else { return nil }
        return URL(filePath: path, directoryHint: .inferFromPath)
    }

    /// Display order for `query` under `filter`: pinned entries first, each block newest-first.
    func search(_ query: String, filter: ClipboardFilter) -> [ClipboardItem] {
        // Load-bearing: a settled OCR query changes the answer without `items` changing.
        _ = searchRevision
        let q = query.trimmingCharacters(in: .whitespaces)
        // The filter joins the key: `rows` rebuilds per render, so a query-only memo goes stale.
        if let searchCache, searchCache.query == q, searchCache.filter == filter,
            searchCache.day == nil || searchCache.day == startOfToday
        {
            return searchCache.result
        }
        let parsed = ClipboardQuery(q)
        let search = resolve(parsed, typed: q, filter: filter)
        updateTextSearch(search)
        // Filtering after the split leaves a matching pin in the Pinned section, in pin order.
        let result = search.map { $0.filter.apply(to: unfiltered($0)) } ?? []
        searchCache = (q, filter, parsed.days.isEmpty ? nil : startOfToday, result)
        return result
    }

    private var startOfToday: Date {
        let (now, calendar) = clock()
        return calendar.startOfDay(for: now)
    }

    /// Nil when the menu and the query ask for different types, which nothing can satisfy.
    private func resolve(
        _ query: ClipboardQuery, typed: String, filter: ClipboardFilter
    ) -> ResolvedSearch? {
        guard let type = query.type(within: filter) else { return nil }
        let (now, calendar) = clock()
        let narrowing = query.narrowing(
            now: now, calendar: calendar, knownSources: knownSources, appName: { self.appName($0) })
        return ResolvedSearch(typed: typed, text: query.text, filter: type, narrowing: narrowing)
    }

    /// Every app that history was copied from, those past the memory window included.
    private var knownSources: Set<String> {
        var sources = Set(items.compactMap(\.sourceBundleID))
        // Spelled out, or the planner cannot use the partial index and walks every clip's text.
        let sql = "SELECT DISTINCT source_app FROM items WHERE source_app IS NOT NULL"
        guard db != nil, let stmt = prepare(sql) else { return sources }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let source = Self.columnString(stmt, 0) { sources.insert(source) }
        }
        return sources
    }

    /// Row index of `item` as currently listed, so the palette can follow a row that moved.
    func rowIndex(of item: ClipboardItem, in query: String, filter: ClipboardFilter) -> Int? {
        search(query, filter: filter).firstIndex { $0.id == item.id }
    }

    /// The Nth visible pinned entry under `query` and `filter`, where 0 is the first pinned row.
    func pinnedItem(at index: Int, in query: String, filter: ClipboardFilter) -> ClipboardItem? {
        guard index >= 0 else { return nil }
        return search(query, filter: filter).prefix(while: \.isPinned).dropFirst(index).first
    }

    /// Where a reset lands: past the pins to the newest clip, or on the first match once typed.
    func landingIndex(in query: String, filter: ClipboardFilter) -> Int {
        guard query.trimmingCharacters(in: .whitespaces).isEmpty else { return 0 }
        return search(query, filter: filter).firstIndex { !$0.isPinned } ?? 0
    }

    private func unfiltered(_ search: ResolvedSearch) -> [ClipboardItem] {
        let (filter, narrowing) = (search.filter, search.narrowing)
        guard !search.text.isEmpty else { return narrowing.apply(to: orderedItems) }
        // Pins are matched in memory: all resident, and the LIMIT would otherwise drop one.
        let ordinary = narrowing.apply(
            to: pinnedItems.filter { $0.matches(search.text) }
                + runSearch(search).filter { !$0.isPinned })
        guard !textSearchMatches.isEmpty else { return ordinary }
        let ordinaryIDs = Set(ordinary.map(\.id))
        let additional = narrowing.apply(
            to: textSearchMatches.filter { !ordinaryIDs.contains($0.id) })
        let pins = (ordinary + additional).filter(\.isPinned)
            .sorted { ($0.pinnedAt ?? .distantFuture) < ($1.pinnedAt ?? .distantFuture) }
        let unpinned = ordinary.filter { !$0.isPinned }
        // OCR-only rows fill what is left of the budget the FTS `LIMIT` gives ordinary ones.
        let remaining = max(0, Self.searchLimit - filter.apply(to: unpinned).count)
        // `Array(…)` spelled out: left open, `prefix` resolves as `Sequence` and the chain fails.
        let extra = Array(filter.apply(to: additional.filter { !$0.isPinned }).prefix(remaining))
        return pins + unpinned + extra
    }

    private func runSearch(_ search: ResolvedSearch) -> [ClipboardItem] {
        // An image row has no text of its own, so every hit would be filtered straight out.
        guard search.filter != .image else { return [] }
        let q = search.text
        // Trigram FTS needs ≥3 characters; shorter queries filter the in-memory window.
        guard db != nil, q.count >= 3 else { return fallbackSearch(q) }
        let narrowed = search.narrowing.isEmpty ? nil : prepareNarrowedSearch(search)
        defer { sqlite3_finalize(narrowed) }
        guard let stmt = narrowed ?? searchStmt else { return fallbackSearch(q) }
        let match = "\"" + q.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        sqlite3_bind_text(stmt, 1, match, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int(stmt, 2, Int32(Self.searchLimit))
        if let kind = Self.storedKind(under: search.filter) {
            sqlite3_bind_text(stmt, 6, kind.rawValue, -1, SQLITE_TRANSIENT)
        }
        var results: [ClipboardItem] = []
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            if let item = Self.row(stmt) { results.append(item) }
            status = sqlite3_step(stmt)
        }
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        return status == SQLITE_DONE ? results : fallbackSearch(q)
    }

    /// The only kind `filter` can match; links, colours and emails are told apart in Swift.
    private static func storedKind(under filter: ClipboardFilter) -> ClipboardItem.Kind? {
        switch filter {
        case .all: nil
        case .text, .link, .color, .email: .text
        case .image: .image
        case .file: .file
        }
    }

    /// Prepared per search, so the statement a plain query runs carries no terms it never uses.
    private func prepareNarrowedSearch(_ search: ResolvedSearch) -> OpaquePointer? {
        let stmt = prepare(Self.searchSQL(matching: "\(Self.narrowingSQL) AND"))
        Self.bind(search.narrowing, to: stmt)
        return stmt
    }

    /// The unary `+` keeps the date index out of it, so the FTS match still drives the plan.
    nonisolated private static let narrowingSQL = """
        (?3 IS NULL OR i.source_app IN (SELECT value FROM json_each(?3)))
          AND +i.created_at >= ?4 AND +i.created_at < ?5
        """

    nonisolated private static func bind(
        _ narrowing: ClipboardQuery.Narrowing, to stmt: OpaquePointer?
    ) {
        if let sources = narrowing.sources, let list = try? JSONEncoder().encode(sources),
            let json = String(bytes: list, encoding: .utf8)
        {
            sqlite3_bind_text(stmt, 3, json, -1, SQLITE_TRANSIENT)
        }
        let created = narrowing.created ?? .distantPast..<(.distantFuture)
        sqlite3_bind_double(stmt, 4, created.lowerBound.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 5, created.upperBound.timeIntervalSince1970)
    }

    private func invalidateSearch(preservingMatches: Bool = false) {
        searchCache = nil
        orderedCache = nil
        textSearchTask?.cancel()
        textSearchTask = nil
        textSearchRequest = nil
        textSearchNeedsRefresh = preservingMatches && textSearch != nil
        if !preservingMatches {
            textSearch = nil
            textSearchMatches = []
        }
    }

    func setTextSearchActive(_ active: Bool) {
        guard textSearchActive != active else { return }
        textSearchActive = active
        guard textSearchEnabled else { return }
        invalidateSearch()
        searchRevision += 1
    }

    private func updateTextSearch(_ search: ResolvedSearch?) {
        guard let search, textSearchEnabled, textSearchActive, !search.text.isEmpty,
            search.filter == .all || search.filter == .image || search.filter == .file
        else {
            if textSearch != nil { invalidateSearch() }
            return
        }
        guard textSearch != search || textSearchNeedsRefresh else { return }
        invalidateSearch(preservingMatches: textSearch == search)
        textSearchNeedsRefresh = false
        textSearch = search
        let request = UUID()
        textSearchRequest = request
        let url = dbURL
        let query = search.typed
        let residentIDs = search.text.count < 3 ? Set(items.map(\.id)) : nil
        textSearchTask = Task(priority: .userInitiated) { [weak self] in
            let worker = Task.detached(priority: .userInitiated) {
                Self.extractedMatches(in: url, for: search, residentIDs: residentIDs)
            }
            let matches = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, let self, self.textSearchRequest == request else { return }
            let previous = self.searchCache
            self.textSearchMatches = matches
            self.textSearchTask = nil
            self.searchCache = nil
            self.searchRevision += 1
            if let previous, previous.query == query {
                let current = self.search(query, filter: previous.filter)
                self.onSearchResultsChanged?(query, previous.result, current)
            }
        }
    }

    nonisolated private static func extractedMatches(
        in url: URL, for search: ResolvedSearch, residentIDs: Set<UUID>?
    ) -> [ClipboardItem] {
        let (query, filter) = (search.text, search.filter)
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close_v2(db)
            return []
        }
        defer { sqlite3_close_v2(db) }
        sqlite3_exec(db, "PRAGMA cache_size=-2048", nil, nil, nil)
        sqlite3_progress_handler(db, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        let isShort = query.count < 3
        let kind = filter == .image ? "i.kind = 'image'" : filter == .file ? "i.kind = 'file'" : "1"
        let eligible = search.narrowing.isEmpty ? kind : "\(kind) AND \(narrowingSQL)"
        let columns = "i.id, i.kind, i.text, i.image_path, i.created_at, i.source_app, i.pinned_at"
        let sql =
            isShort
            ? """
            SELECT \(columns), t.text FROM item_text t JOIN items i ON i.id = t.item_id
            WHERE \(eligible) AND (i.pinned_at IS NOT NULL OR i.rowid >= COALESCE(
              (SELECT rowid FROM items WHERE pinned_at IS NULL ORDER BY rowid DESC LIMIT 1 OFFSET \(memoryWindow - 1)), 0))
            ORDER BY i.pinned_at IS NULL, i.pinned_at, i.rowid DESC
            """
            : """
            SELECT * FROM (
              SELECT \(columns), NULL AS recognized, i.rowid AS rid FROM items i
                WHERE i.pinned_at IS NULL AND i.rowid IN (
                SELECT i.rowid FROM item_text_fts f
                  JOIN item_text t ON t.rowid = f.rowid JOIN items i ON i.id = t.item_id
                WHERE item_text_fts MATCH ?1 AND \(eligible)
                ORDER BY i.rowid DESC
                LIMIT \(searchLimit) + (SELECT COUNT(*) FROM items WHERE pinned_at IS NOT NULL)
              )
              UNION ALL
              SELECT \(columns), t.text AS recognized, i.rowid AS rid
                FROM items i JOIN item_text t ON t.item_id = i.id
                WHERE i.pinned_at IS NOT NULL AND \(eligible)
            ) ORDER BY pinned_at IS NULL, pinned_at, rid DESC
            """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        if !search.narrowing.isEmpty { bind(search.narrowing, to: stmt) }
        if !isShort {
            let match = "\"" + query.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            sqlite3_bind_text(stmt, 1, match, -1, SQLITE_TRANSIENT)
        }
        var matches: [ClipboardItem] = []
        var unpinned = 0
        while !Task.isCancelled, sqlite3_step(stmt) == SQLITE_ROW {
            guard let item = row(stmt) else { continue }
            if let residentIDs, !residentIDs.contains(item.id) { continue }
            if isShort || item.isPinned,
                columnString(stmt, 7)?.localizedCaseInsensitiveContains(query) != true
            {
                continue
            }
            matches.append(item)
            if !item.isPinned { unpinned += 1 }
            if unpinned == searchLimit { break }
        }
        return Task.isCancelled ? [] : matches
    }

    // MARK: - Private

    private func fallbackSearch(_ q: String) -> [ClipboardItem] {
        items.filter { $0.matches(q) }
    }

    private var orderedItems: [ClipboardItem] {
        if let orderedCache { return orderedCache }
        let pinned = pinnedItems
        // An unpinned history renders `items` as-is, so it never pays for the split.
        let result = pinned.isEmpty ? items : pinned + items.filter { !$0.isPinned }
        orderedCache = result
        return result
    }

    /// The Pinned section in pin order, so a new pin joins the end rather than the head.
    private var pinnedItems: [ClipboardItem] {
        items.filter(\.isPinned)
            .sorted { ($0.pinnedAt ?? .distantFuture) < ($1.pinnedAt ?? .distantFuture) }
    }

    /// The row as it stands: an open menu holds its copy through a pin, an edit or a delete.
    private func live(_ item: ClipboardItem) -> ClipboardItem? {
        if let resident = items.first(where: { $0.id == item.id }) { return resident }
        guard db != nil,
            let stmt = prepare(
                """
                SELECT id, kind, text, image_path, created_at, source_app, pinned_at
                FROM items WHERE id = ?1
                """)
        else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_ROW ? Self.row(stmt) : nil
    }

    /// The row keeps its place and gains a stamp, which heads the Pinned section.
    private func pin(_ item: ClipboardItem) {
        guard let live = live(item) else { return }
        let stamp = Date()
        let pinned = live.with(pinnedAt: stamp)
        if let stmt = pinStmt {
            sqlite3_bind_double(stmt, 1, stamp.timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, item.id.uuidString, -1, SQLITE_TRANSIENT)
            guard Self.finish(stmt), sqlite3_changes(db) > 0 else {
                return report("Couldn’t pin that entry.")
            }
        }
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = pinned
        } else {
            // Pinned from an FTS hit outside the window, so splice it in by recency.
            let index = items.firstIndex { $0.createdAt < pinned.createdAt } ?? items.count
            items.insert(pinned, at: index)
        }
    }

    /// Unpinning rejoins as the newest entry. See docs/features/clipboard.md#pinned-entries.
    private func unpin(_ item: ClipboardItem) {
        guard let live = live(item) else { return }
        guard reinsert(live.with(createdAt: Date(), pinnedAt: nil)) else {
            return report("Couldn’t unpin that entry.")
        }
        // Its bytes were exempt while pinned, so the bound no longer covers them.
        storageBound = nil
        enforceLimits()
    }

    private func reinsert(_ updated: ClipboardItem) -> Bool {
        guard db == nil || rewriteLeading(updated) else { return false }
        // Array ops also cover items surfaced by FTS from beyond the in-memory window.
        publish([updated], over: items.filter { $0.id != updated.id })
        return true
    }

    /// A repeated copy leads history again, keeping its id, its pin and everything derived from it.
    private func recapture(
        _ existing: ClipboardItem, from sourceBundleID: String?, adding bytes: Int = 0,
        alongside write: () -> Bool = { true }
    ) {
        let updated = existing.with(
            createdAt: Date(), sourceBundleID: sourceBundleID, pinnedAt: existing.pinnedAt)
        let status = db == nil ? SQLITE_OK : transaction { rewriteLeading(updated) && write() }
        guard status == SQLITE_OK else {
            return report("Couldn’t save to clipboard history.", status, isRoutine: true)
        }
        storageBound? += Int64(bytes)
        publish([updated], over: items.filter { $0.id != updated.id })
        prune()
    }

    /// Rewrites the row under its id, keeping its derived text; false if there is no such row.
    private func rewriteLeading(_ updated: ClipboardItem) -> Bool {
        guard
            let stmt = prepare(
                """
                UPDATE items SET rowid = (SELECT COALESCE(MAX(rowid), 0) + 1 FROM items),
                  created_at = ?1, pinned_at = ?2, source_app = ?3 WHERE id = ?4
                """)
        else { return false }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, updated.createdAt.timeIntervalSince1970)
        if let stamp = updated.pinnedAt {
            sqlite3_bind_double(stmt, 2, stamp.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 2)
        }
        if let source = updated.sourceBundleID {
            sqlite3_bind_text(stmt, 3, source, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 3)
        }
        sqlite3_bind_text(stmt, 4, updated.id.uuidString, -1, SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_DONE && sqlite3_changes(db) > 0
    }

    /// A pinned copy is preferred, so repeating it never leaves a loose twin beside the pin.
    private func storedText(_ text: String) -> ClipboardItem? {
        guard db != nil else { return items.first { $0.kind == .text && $0.text == text } }
        let stmt = prepare(
            """
            SELECT id, kind, text, image_path, created_at, source_app, pinned_at FROM items
            WHERE kind = 'text' AND substr(text, 1, 64) = substr(?1, 1, 64) AND text = ?1
            ORDER BY pinned_at IS NULL, rowid DESC LIMIT 1
            """)
        defer { sqlite3_finalize(stmt) }
        // Its whole length, or text holding a NUL would match the clip that ends where it does.
        sqlite3_bind_text(stmt, 1, text, Int32(text.utf8.count), SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_ROW ? Self.row(stmt) : nil
    }

    /// Only a clip whose file is still there, or the copy would be dropped for a dead row.
    nonisolated private static func storedImage(
        sha256: String, in db: OpaquePointer?
    ) -> ClipboardItem? {
        let sql = """
            SELECT i.id, i.kind, i.text, i.image_path, i.created_at, i.source_app, i.pinned_at
            FROM item_hash h JOIN items i ON i.id = h.item_id
            WHERE h.sha256 = ?1 AND i.kind = 'image' ORDER BY i.pinned_at IS NULL, i.rowid DESC
            """
        var stmt: OpaquePointer?
        guard db != nil, sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, sha256, -1, SQLITE_TRANSIENT)
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let item = row(stmt), let path = item.imagePath,
                FileManager.default.fileExists(atPath: path)
            else { continue }
            return item
        }
        return nil
    }

    private func setRich(rtf: Data?, html: Data?, of item: ClipboardItem) -> Bool {
        let stmt = prepare("INSERT OR REPLACE INTO item_rich(item_id, rtf, html) VALUES(?1, ?2, ?3)")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
        for (index, data) in [(Int32(2), rtf), (3, html)] {
            _ = data?.withUnsafeBytes {
                sqlite3_bind_blob(stmt, index, $0.baseAddress, Int32($0.count), SQLITE_TRANSIENT)
            }
        }
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    private func setHash(_ sha256: String, of item: ClipboardItem) -> Bool {
        let stmt = prepare("INSERT OR REPLACE INTO item_hash(item_id, sha256) VALUES(?1, ?2)")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, sha256, -1, SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_DONE
    }

    /// Puts `added` in front, the last of them leading, and writes `items` once for the lot.
    private func publish(_ added: [ClipboardItem], over older: [ClipboardItem]) {
        var window = added.reversed() + older
        for _ in added { Self.trim(&window) }
        items = window
    }

    /// Cap the in-memory window, but never drop a pinned row: those render however old they are.
    private static func trim(_ window: inout [ClipboardItem]) {
        guard window.count > memoryWindow, let index = window.lastIndex(where: { !$0.isPinned })
        else { return }
        window.remove(at: index)
    }

    /// Oldest first. False leaves both the table and `items` as they were.
    @discardableResult
    private func insert(
        _ added: [ClipboardItem], adding bytes: Int = 0, alongside write: () -> Bool = { true }
    ) -> Bool {
        guard store(added, alongside: write) else { return false }
        storageBound? += Int64(bytes)
        publish(added, over: items)
        prune()
        return true
    }

    /// All of the rows or none. Without a database the history is this session's, and it succeeds.
    private func store(_ added: [ClipboardItem], alongside write: () -> Bool) -> Bool {
        guard let stmt = insertStmt else { return true }
        let status = transaction {
            added.allSatisfy { Self.bindAndInsert(stmt, $0) == SQLITE_DONE } && write()
        }
        if status != SQLITE_OK {
            report("Couldn’t save to clipboard history.", status, isRoutine: true)
        }
        return status == SQLITE_OK
    }

    /// All of `body` or none; the refusal's own code is read before a rollback can clear it.
    private func transaction(_ body: () -> Bool) -> Int32 {
        if execute("BEGIN IMMEDIATE"), body(), execute("COMMIT") { return SQLITE_OK }
        let status = sqlite3_extended_errcode(db)
        _ = execute("ROLLBACK")
        return status == SQLITE_OK ? SQLITE_ERROR : status
    }

    private func execute(_ sql: String) -> Bool {
        sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    /// Steps a cached write and leaves it ready for the next; false means nothing was written.
    private static func finish(_ stmt: OpaquePointer) -> Bool {
        let status = sqlite3_step(stmt)
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        return status == SQLITE_DONE
    }

    nonisolated private static func bindAndInsert(_ stmt: OpaquePointer, _ item: ClipboardItem) -> Int32 {
        sqlite3_bind_text(stmt, 1, item.id.uuidString, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 2, item.kind.rawValue, -1, SQLITE_TRANSIENT)
        if let text = item.text {
            sqlite3_bind_text(stmt, 3, text, Int32(text.utf8.count), SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 3)
        }
        if let path = item.imagePath {
            sqlite3_bind_text(stmt, 4, path, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 4)
        }
        sqlite3_bind_double(stmt, 5, item.createdAt.timeIntervalSince1970)
        if let source = item.sourceBundleID {
            sqlite3_bind_text(stmt, 6, source, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(stmt, 6)
        }
        if let pinnedAt = item.pinnedAt {
            sqlite3_bind_double(stmt, 7, pinnedAt.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 7)
        }
        let status = sqlite3_step(stmt)
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        return status
    }

    /// Whether a path is inside our images directory; only those are ours to delete.
    private func owns(_ path: String) -> Bool {
        guard path.hasPrefix(imagesDir.path + "/") else { return false }
        let name = path.dropFirst(imagesDir.path.count + 1)
        return !name.isEmpty && name != "." && name != ".." && !name.contains("/")
    }

    private func prune() {
        let cutoff = Date().addingTimeInterval(-maxAge)
        var evicted: Set<UUID> = []
        var hasExpired = db == nil
        if db != nil {
            var blobs: [String] = []
            var bytes = storageBound ?? diskUsage()
            let status = transaction {
                guard let stale = expire(before: cutoff) else { return false }
                blobs = stale
                hasExpired = sqlite3_changes(db) > 0
                guard bytes > maxStorageBytes else { return true }
                guard let overflow = clipsOverCap() else { return false }
                bytes = overflow.kept
                blobs += overflow.clips.compactMap(\.blob)
                evicted = Set(overflow.clips.map(\.id))
                return evicted.allSatisfy(deleteRow)
            }
            guard status == SQLITE_OK else {
                return report("Couldn’t remove old clipboard entries.", status, isRoutine: true)
            }
            hasReportedCaptureFailure = false
            storageBound = bytes
            if hasExpired || !evicted.isEmpty {
                invalidateSearch(preservingMatches: true)
                searchRevision += 1
            }
            Self.removeBlobs(blobs)
        }
        let isGone = { (item: ClipboardItem) in
            !item.isPinned && (item.createdAt < cutoff || evicted.contains(item.id))
        }
        textSearchMatches.removeAll(where: isGone)
        // Any row, not just the oldest: an import puts expired clips ahead of newer ones.
        if !evicted.isEmpty || (hasExpired && items.contains(where: isGone)) {
            items.removeAll(where: isGone)
        }
    }

    private func expire(before cutoff: Date) -> [String]? {
        guard let stmt = deleteStaleStmt else { return nil }
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        sqlite3_bind_double(stmt, 1, cutoff.timeIntervalSince1970)
        return blobsDeleted(by: stmt)
    }

    private func deleteRow(_ id: UUID) -> Bool {
        guard let stmt = deleteByIDStmt else { return false }
        sqlite3_bind_text(stmt, 1, id.uuidString, -1, SQLITE_TRANSIENT)
        return Self.finish(stmt)
    }

    /// Everything on disk, pins and prose included: over the truth, and cheaper than asking rows.
    private func diskUsage() -> Int64 {
        let images = (try? FileManager.default.contentsOfDirectory(atPath: imagesDir.path)) ?? []
        let paths = images.map { imagesDir.path + "/" + $0 } + [dbURL.path, dbURL.path + "-wal"]
        return paths.reduce(0) { $0 + Self.fileSize(atPath: $1) }
    }

    nonisolated private static func fileSize(atPath path: String) -> Int64 {
        var info = stat()
        return stat(path, &info) == 0 ? info.st_size : 0
    }

    /// Newest copy first, since a restored clip has a new rowid. One that won't fit is passed over.
    private func clipsOverCap() -> (clips: [(id: UUID, blob: String?)], kept: Int64)? {
        guard
            let stmt = prepare(
                """
                SELECT i.id, i.image_path, COALESCE(length(r.rtf), 0) + COALESCE(length(r.html), 0)
                FROM items i LEFT JOIN item_rich r ON r.item_id = i.id
                WHERE i.pinned_at IS NULL AND (i.image_path IS NOT NULL OR r.item_id IS NOT NULL)
                ORDER BY i.created_at DESC, i.rowid DESC
                """)
        else { return nil }
        defer { sqlite3_finalize(stmt) }
        var clips: [(id: UUID, blob: String?)] = []
        var kept: Int64 = 0
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            let blob = Self.columnString(stmt, 1).flatMap { owns($0) ? $0 : nil }
            let bytes = sqlite3_column_int64(stmt, 2) + (blob.map(Self.fileSize) ?? 0)
            if kept + bytes <= maxStorageBytes {
                kept += bytes
            } else if bytes > 0, let id = Self.columnString(stmt, 0).flatMap(UUID.init) {
                clips.append((id, blob))
            }
            status = sqlite3_step(stmt)
        }
        guard status == SQLITE_DONE else { return nil }
        return (clips, kept)
    }

    /// Runs a `DELETE … RETURNING image_path`; nil means SQLite kept the rows, so keep their files.
    private func blobsDeleted(by stmt: OpaquePointer) -> [String]? {
        var paths: [String] = []
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            // Only delete files we own; an external reference just loses its row.
            if let path = Self.columnString(stmt, 0), owns(path) { paths.append(path) }
            status = sqlite3_step(stmt)
        }
        return status == SQLITE_DONE ? paths : nil
    }

    /// Off the main actor for the hundreds a retention cut strands, and on a queue adoption awaits.
    private static func removeBlobs(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        ImageDerivative.queue.async {
            for path in paths { removeBlob(atPath: path) }
        }
    }

    private func deleteBlob(_ item: ClipboardItem) {
        guard let path = item.imagePath, owns(path) else { return }
        Self.removeBlob(atPath: path)
    }

    nonisolated private static func removeBlob(atPath path: String) {
        let url = URL(fileURLWithPath: path)
        try? FileManager.default.removeItem(at: url)
        ImageDerivative.removeCopies(of: url)
    }

    /// SQLite's own code for the first step that failed, which closing the handle would lose.
    private func openDatabase() -> Int32 {
        let isNew = !FileManager.default.fileExists(atPath: dbURL.path)
        var status = sqlite3_open_v2(
            dbURL.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard status == SQLITE_OK else { return status }
        // Ahead of the first write, because the WAL copies the main file's permissions.
        if isNew { chmod(dbURL.path, 0o600) }
        sqlite3_busy_timeout(db, Self.busyTimeout)
        let pragmas = "PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;"
        for sql in [pragmas, Self.schema, Self.sidecarSchema] {
            status = sqlite3_exec(db, sql, nil, nil, nil)
            guard status == SQLITE_OK else { return status }
        }
        // Unchecked: without it a repeated copy is only found more slowly.
        _ = execute(Self.textPrefixIndex)
        func required(_ sql: String) -> OpaquePointer? {
            guard status == SQLITE_OK else { return nil }
            let stmt = prepare(sql)
            if stmt == nil { status = sqlite3_errcode(db) }
            return stmt
        }
        insertStmt = required(Self.insertSQL)
        // Two indexed branches, deliberately not one OR. See docs/features/clipboard.md#store.
        loadStmt = required(
            """
            SELECT id, kind, text, image_path, created_at, source_app, pinned_at FROM (
              SELECT rowid AS rid, * FROM items WHERE rowid >= ?1
              UNION ALL
              SELECT rowid AS rid, * FROM items WHERE pinned_at IS NOT NULL AND rowid < ?1
            ) ORDER BY rid DESC
            """)
        windowFloorStmt = required(
            "SELECT rowid FROM items WHERE pinned_at IS NULL ORDER BY rowid DESC LIMIT 1 OFFSET ?")
        searchStmt = required(Self.searchSQL())
        deleteByIDStmt = required("DELETE FROM items WHERE id = ?")
        // Only ever sets a stamp: unpinning rewrites the whole row so it leads the history again.
        pinStmt = required("UPDATE items SET pinned_at = ? WHERE id = ?")
        deleteStaleStmt = required(
            "DELETE FROM items WHERE created_at < ? AND pinned_at IS NULL RETURNING image_path")
        return status
    }

    /// Eligibility sits inside the limit, so rows the caller would drop cannot use it up first.
    private static func searchSQL(matching condition: String = "") -> String {
        """
        SELECT i.id, i.kind, i.text, i.image_path, i.created_at, i.source_app, i.pinned_at
        FROM items_fts JOIN items i ON i.rowid = items_fts.rowid
        WHERE items_fts MATCH ?1 AND (?6 IS NULL OR i.kind = ?6) AND \(condition) i.pinned_at IS NULL
        ORDER BY items_fts.rowid DESC LIMIT ?2
        """
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        return stmt
    }

    private func closeDatabase() {
        [
            insertStmt, loadStmt, windowFloorStmt, searchStmt, deleteByIDStmt, pinStmt,
            deleteStaleStmt
        ].forEach { sqlite3_finalize($0) }
        insertStmt = nil
        loadStmt = nil
        windowFloorStmt = nil
        searchStmt = nil
        deleteByIDStmt = nil
        pinStmt = nil
        deleteStaleStmt = nil
        sqlite3_close_v2(db)
        db = nil
    }

    /// Streams an import into the file off-main and answers with the rows that were committed.
    nonisolated static func importStoredItems(
        inDatabaseAt url: URL, adoptingImagesInto imagesDirectory: URL? = nil,
        _ items: some Sequence<ClipboardItem>
    ) -> Int {
        var keys: Set<Int> = []
        forEachStoredItem(inDatabaseAt: url) { keys.insert(importKey($0)) }

        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close_v2(db)
            return 0
        }
        defer { sqlite3_close_v2(db) }
        // A capture from the poller can hold the write lock; without this the import truncates.
        sqlite3_busy_timeout(db, 5_000)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return 0
        }
        defer { sqlite3_finalize(stmt) }
        // One transaction for the batch: ~1 WAL commit rather than one per row.
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return 0 }
        // Or a file reused below could still be on its way out with the row that last held it.
        if imagesDirectory != nil { ImageDerivative.queue.sync {} }
        var inserted = 0
        var adopted: [String] = []
        var images: [ClipboardItem] = []
        var status = SQLITE_DONE
        for staged in items {
            var item = adoptionTarget(staged, in: imagesDirectory)
            let adopts = item.imagePath != staged.imagePath
            guard keys.insert(importKey(item)).inserted else {
                // The clip is here already, so all the backup can add is a file it has lost.
                if adopts, let path = item.imagePath, fileType(atPath: path) == nil {
                    _ = adoptBlob(from: staged.imagePath, to: path)
                }
                continue
            }
            var blob: String?
            if adopts {
                var adoption = adoptBlob(from: staged.imagePath, to: item.imagePath)
                if adoption == .taken {
                    // Known by its content, or each repeat of the restore would add another copy.
                    guard !isStored(imageAt: staged.imagePath, in: db) else { continue }
                    item = adoptionTarget(staged, in: imagesDirectory, named: UUID().uuidString + ".png")
                    adoption = adoptBlob(from: staged.imagePath, to: item.imagePath)
                }
                switch adoption {
                case .created: blob = item.imagePath
                case .existing: break
                case .taken, .failed: continue
                }
            }
            status = bindAndInsert(stmt, item)
            // An id already in the table refuses one row; it is no reason to lose the rest.
            if status == SQLITE_CONSTRAINT {
                if let blob { removeBlob(atPath: blob) }
                continue
            }
            if let blob { adopted.append(blob) }
            guard status == SQLITE_DONE else { break }
            inserted += 1
            if adopts { images.append(item) }
        }
        if status == SQLITE_DONE || status == SQLITE_CONSTRAINT,
            sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK
        {
            storeHashes(of: images, in: db)
            return inserted
        }
        sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
        for path in adopted { removeBlob(atPath: path) }
        return 0
    }

    /// Hashed after the rows commit, so no copy made meanwhile is refused for want of the lock.
    nonisolated private static func storeHashes(of images: [ClipboardItem], in db: OpaquePointer?) {
        let hashes = images.compactMap { item in
            item.imagePath
                .flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0), options: .mappedIfSafe) }
                .map { (id: item.id, sha256: sha256(of: $0)) }
        }
        var stmt: OpaquePointer?
        // Selects the row rather than naming it, so a clip deleted meanwhile leaves no hash behind.
        let sql = "INSERT OR IGNORE INTO item_hash(item_id, sha256) SELECT id, ?2 FROM items WHERE id = ?1"
        guard !hashes.isEmpty, sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return }
        for hash in hashes {
            sqlite3_bind_text(stmt, 1, hash.id.uuidString, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, hash.sha256, -1, SQLITE_TRANSIENT)
            sqlite3_step(stmt)
            sqlite3_reset(stmt)
        }
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
    }

    nonisolated private static func sha256(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Hashed, never held: a whole history's text must not sit in memory to dedupe an import.
    nonisolated private static func importKey(_ item: ClipboardItem) -> Int {
        var hasher = Hasher()
        hasher.combine(item.kind)
        // Keyed off `text` for everything but an image, or every file entry hashes alike.
        hasher.combine(item.kind == .image ? item.imagePath : item.text)
        return hasher.finalize()
    }

    /// Keeps the staged blob's name, so a backup imported twice lands on paths its rows dedupe on.
    nonisolated private static func adoptionTarget(
        _ item: ClipboardItem, in directory: URL?, named name: String? = nil
    ) -> ClipboardItem {
        guard let directory, item.kind == .image, let path = item.imagePath else { return item }
        let name = name ?? URL(fileURLWithPath: path).lastPathComponent
        return ClipboardItem(
            id: item.id, kind: .image, text: nil,
            imagePath: directory.appendingPathComponent(name).path, createdAt: item.createdAt,
            sourceBundleID: item.sourceBundleID, pinnedAt: item.pinnedAt)
    }

    /// Whether a clip already holds these pixels, whatever its file is called.
    nonisolated private static func isStored(imageAt path: String?, in db: OpaquePointer?) -> Bool {
        guard let path,
            let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        else { return false }
        return storedImage(sha256: sha256(of: data), in: db) != nil
    }

    /// `S_IFREG` and its kin, never following a link; nil when nothing is there.
    nonisolated private static func fileType(atPath path: String) -> mode_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    private enum BlobAdoption { case created, existing, taken, failed }

    /// Reuses a file only when it holds the same image, and never writes over one that does not.
    nonisolated private static func adoptBlob(
        from source: String?, to destination: String?
    ) -> BlobAdoption {
        guard let source, let destination, fileType(atPath: source) == S_IFREG else { return .failed }
        if let type = fileType(atPath: destination) {
            let matches =
                type == S_IFREG
                && FileManager.default.contentsEqual(atPath: source, andPath: destination)
            return matches ? .existing : .taken
        }
        let from = URL(fileURLWithPath: source)
        let to = URL(fileURLWithPath: destination)
        let moved =
            (try? FileManager.default.moveItem(at: from, to: to)) != nil
            || (try? FileManager.default.copyItem(at: from, to: to)) != nil
        guard moved else { return .failed }
        _ = chmod(destination, 0o600)
        return .created
    }

    /// Past the memory window, off-main. `READWRITE` because a WAL reader still writes `-shm`.
    nonisolated static func forEachStoredItem(
        inDatabaseAt url: URL, _ body: (ClipboardItem) -> Void
    ) {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close_v2(db)
            return
        }
        defer { sqlite3_close_v2(db) }
        var stmt: OpaquePointer?
        let sql = """
            SELECT id, kind, text, image_path, created_at, source_app, pinned_at
            FROM items ORDER BY rowid
            """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = row(stmt) { body(item) }
        }
    }

    nonisolated private static func row(_ stmt: OpaquePointer?) -> ClipboardItem? {
        guard let idString = columnString(stmt, 0), let id = UUID(uuidString: idString),
            let kindString = columnString(stmt, 1),
            let kind = ClipboardItem.Kind(rawValue: kindString)
        else { return nil }
        return ClipboardItem(
            id: id, kind: kind, text: columnString(stmt, 2), imagePath: columnString(stmt, 3),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
            sourceBundleID: columnString(stmt, 5), pinnedAt: columnDate(stmt, 6))
    }

    nonisolated private static func columnDate(_ stmt: OpaquePointer?, _ index: Int32) -> Date? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, index))
    }

    /// Nil for an empty blob as well as a missing one.
    nonisolated private static func columnData(_ stmt: OpaquePointer?, _ index: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, index)))
    }

    nonisolated private static func columnString(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, index))
        return String(decoding: UnsafeBufferPointer(start: ptr, count: count), as: UTF8.self)
    }
}
