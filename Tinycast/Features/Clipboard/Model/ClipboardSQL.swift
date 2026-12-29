import Foundation
import SQLite3

// Spelled as the C macro in sqlite3.h, which isn't imported into Swift.
let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// The table's shape and how a clip maps onto a row, shared by every connection to it.
enum ClipboardSQL {
    /// The order `row` reads them in.
    static func columns(of table: String) -> String {
        ["id", "kind", "text", "image_path", "created_at", "source_app", "pinned_at"]
            .map { "\(table).\($0)" }.joined(separator: ", ")
    }

    static let insert = """
        INSERT INTO items(id, kind, text, image_path, created_at, source_app, pinned_at)
        VALUES(?,?,?,?,?,?,?)
        """

    /// Eligibility sits inside the limit, so rows the caller would drop cannot use it up first.
    static func search(matching condition: String = "") -> String {
        """
        SELECT \(columns(of: "i"))
        FROM items_fts JOIN items i ON i.rowid = items_fts.rowid
        WHERE items_fts MATCH ?1 AND (?6 IS NULL OR i.kind = ?6) AND \(condition) i.pinned_at IS NULL
        ORDER BY items_fts.rowid DESC LIMIT ?2
        """
    }

    /// The unary `+` keeps the date index out of it, so the FTS match still drives the plan.
    static let narrowing = """
        (?3 IS NULL OR i.source_app IN (SELECT value FROM json_each(?3)))
          AND +i.created_at >= ?4 AND +i.created_at < ?5
        """

    static func bind(_ narrowing: ClipboardQuery.Narrowing, to stmt: OpaquePointer?) {
        if let sources = narrowing.sources, let list = try? JSONEncoder().encode(sources),
            let json = String(bytes: list, encoding: .utf8)
        {
            sqlite3_bind_text(stmt, 3, json, -1, SQLITE_TRANSIENT)
        }
        let created = narrowing.created ?? .distantPast..<(.distantFuture)
        sqlite3_bind_double(stmt, 4, created.lowerBound.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 5, created.upperBound.timeIntervalSince1970)
    }

    static let schema = """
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
    static let sidecarSchema = """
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
    static let textPrefixIndex = """
        CREATE INDEX IF NOT EXISTS items_text_prefix ON items(substr(text, 1, 64)) WHERE kind = 'text'
        """

    static let extractionSchema = """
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

    static func insert(_ item: ClipboardItem, with stmt: OpaquePointer) -> Int32 {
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

    static func row(_ stmt: OpaquePointer?) -> ClipboardItem? {
        guard let idString = string(stmt, 0), let id = UUID(uuidString: idString),
            let kindString = string(stmt, 1),
            let kind = ClipboardItem.Kind(rawValue: kindString)
        else { return nil }
        return ClipboardItem(
            id: id, kind: kind, text: string(stmt, 2), imagePath: string(stmt, 3),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4)),
            sourceBundleID: string(stmt, 5), pinnedAt: date(stmt, 6))
    }

    static func date(_ stmt: OpaquePointer?, _ index: Int32) -> Date? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return Date(timeIntervalSince1970: sqlite3_column_double(stmt, index))
    }

    /// Nil for an empty blob as well as a missing one.
    static func data(_ stmt: OpaquePointer?, _ index: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, index)))
    }

    static func string(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, index))
        return String(decoding: UnsafeBufferPointer(start: ptr, count: count), as: UTF8.self)
    }

    /// Only a clip whose file is still there, or the copy would be dropped for a dead row.
    static func storedImage(sha256: String, in db: OpaquePointer?) -> ClipboardItem? {
        let sql = """
            SELECT \(columns(of: "i"))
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
}
