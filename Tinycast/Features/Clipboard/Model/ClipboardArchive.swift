import Foundation
import SQLite3

/// Whole-history reads and writes for a backup, off-main and on connections of their own.
enum ClipboardArchive {
    /// Past the memory window, off-main. `READWRITE` because a WAL reader still writes `-shm`.
    static func forEachItem(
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
            if let item = ClipboardSQL.row(stmt) { body(item) }
        }
    }

    /// Streams an import into the file off-main and answers with the rows that were committed.
    static func importItems(
        inDatabaseAt url: URL, adoptingImagesInto imagesDirectory: URL? = nil,
        _ items: some Sequence<ClipboardItem>
    ) -> Int {
        var keys: Set<Int> = []
        forEachItem(inDatabaseAt: url) { keys.insert(importKey($0)) }

        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close_v2(db)
            return 0
        }
        defer { sqlite3_close_v2(db) }
        // A capture from the poller can hold the write lock; without this the import truncates.
        sqlite3_busy_timeout(db, 5_000)
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, ClipboardSQL.insert, -1, &stmt, nil) == SQLITE_OK, let stmt else {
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
            let isNew = keys.insert(importKey(item)).inserted
            guard isNew || adopts else { continue }
            var blob: String?
            if adopts {
                var adoption = adoptBlob(from: staged.imagePath, to: item.imagePath)
                // A known path may repair a missing file or collide with a different image.
                guard isNew || adoption == .taken else { continue }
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
            status = ClipboardSQL.insert(item, with: stmt)
            // An id already in the table refuses one row; it is no reason to lose the rest.
            if status == SQLITE_CONSTRAINT {
                if let blob { ClipboardBlob.remove(atPath: blob) }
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
        for path in adopted { ClipboardBlob.remove(atPath: path) }
        return 0
    }

    /// Hashed after the rows commit, so no copy made meanwhile is refused for want of the lock.
    private static func storeHashes(of images: [ClipboardItem], in db: OpaquePointer?) {
        let hashes = images.compactMap { item in
            item.imagePath
                .flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0), options: .mappedIfSafe) }
                .map { (id: item.id, sha256: ClipboardBlob.sha256(of: $0)) }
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

    /// Hashed, never held: a whole history's text must not sit in memory to dedupe an import.
    private static func importKey(_ item: ClipboardItem) -> Int {
        var hasher = Hasher()
        hasher.combine(item.kind)
        // Keyed off `text` for everything but an image, or every file entry hashes alike.
        hasher.combine(item.kind == .image ? item.imagePath : item.text)
        return hasher.finalize()
    }

    /// Keeps the staged blob's name, so a backup imported twice lands on paths its rows dedupe on.
    private static func adoptionTarget(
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
    private static func isStored(imageAt path: String?, in db: OpaquePointer?) -> Bool {
        guard let path,
            let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
        else { return false }
        return ClipboardSQL.storedImage(sha256: ClipboardBlob.sha256(of: data), in: db) != nil
    }

    /// `S_IFREG` and its kin, never following a link; nil when nothing is there.
    private static func fileType(atPath path: String) -> mode_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }

    private enum BlobAdoption { case created, existing, taken, failed }

    /// Reuses a file only when it holds the same image, and never writes over one that does not.
    private static func adoptBlob(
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
}
