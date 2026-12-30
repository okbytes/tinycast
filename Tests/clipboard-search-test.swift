import Foundation
import SQLite3

@main
@MainActor
struct ClipboardSearchTests {
    static var checks = 0
    static let queries = [
        "", " ", "a", "al", "common", "invoice", "rare", "absent-value",
        "COMMON", "café", "日本語", "say \"yes\"", "  common  ", "pdf"
    ]

    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-search-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ClipboardStore(directory: directory)
        store.maxAge = ClipboardRetention.forever.maxAge
        let now = Date()
        let entries = (0..<2500).map { index in
            let kind: ClipboardItem.Kind = index % 3 == 0 ? .text : index % 3 == 1 ? .file : .image
            let suffix = " \(index) café 日本語 say \"yes\"" + (index % 401 == 0 ? " rare" : "")
            return ClipboardItem(
                id: UUID(), kind: kind,
                text: kind == .text
                    ? "Common alphabet" + suffix : kind == .file ? "/fixture/common\(index).pdf" : nil,
                imagePath: kind == .image ? "/fixture/\(index).png" : nil,
                createdAt: now.addingTimeInterval(Double(-index)), sourceBundleID: nil,
                pinnedAt: index < 220 ? now.addingTimeInterval(Double(-index)) : nil)
        }
        insert(entries, into: store)
        queriesParse()
        compare(store, phase: "mixed history")
        cachedSearchesStayObserved(in: directory.appendingPathComponent("observed"))
        eligibleRowsAreNotCrowdedOut(in: directory.appendingPathComponent("crowded"))
        operatorsNarrowTheSearch(in: directory.appendingPathComponent("operators"))
        store.promote(entries[400])
        store.togglePinned(entries[401])
        compare(store, phase: "promotion and pinning")
        store.togglePinned(store.items.first { $0.id == entries[401].id }!)
        store.remove(entries[400])
        compare(store, phase: "unpinned and deleted")
        store.close()
        store.open()
        store.load()
        compare(store, phase: "reopened")
        store.clearAll()
        compare(store, phase: "cleared")
        store.close()
        for query in queries { precondition(store.search(query, filter: .all).isEmpty) }
        print("\(checks) search comparisons passed")
    }

    /// A view that last drew from the memo has to hear of the next copy as one that searched would.
    static func cachedSearchesStayObserved(in directory: URL) {
        let store = ClipboardStore(directory: directory)
        for query in ["", "probe"] {
            store.addText("probe seed \(query)", sourceBundleID: nil)
            let before = store.search(query, filter: .all).count
            nonisolated(unsafe) var heard = false
            withObservationTracking {
                precondition(store.search(query, filter: .all).count == before)
            } onChange: {
                heard = true
            }
            store.addText("probe fresh \(query)", sourceBundleID: nil)
            precondition(heard, "a cached \(query) search missed a new copy")
            precondition(store.search(query, filter: .all).count == before + 1)
            checks += 1
        }
    }

    /// Newer pins and prose used to fill the limit and leave the matching files out.
    static func eligibleRowsAreNotCrowdedOut(in directory: URL) {
        let store = ClipboardStore(directory: directory)
        let now = Date()
        let entries = (0..<500).map { index in
            ClipboardItem(
                id: UUID(), kind: index < 10 ? .file : .text, text: "/needle/\(index)",
                imagePath: nil, createdAt: now.addingTimeInterval(Double(index - 500)),
                sourceBundleID: nil,
                pinnedAt: index >= 260 ? now.addingTimeInterval(Double(index)) : nil)
        }
        insert(entries, into: store)
        precondition(
            store.search("needle", filter: .file).map(\.id) == entries.prefix(10).reversed().map(\.id),
            "every matching file is found behind 240 pins and 250 text entries")
        let all = store.search("needle", filter: .all)
        precondition(all.prefix(240).map(\.id) == entries.suffix(240).map(\.id), "pins lead in pin order")
        precondition(
            all.dropFirst(240).map(\.id) == entries[60..<260].reversed().map(\.id),
            "and the newest 200 unpinned matches follow")
        checks += 3

        store.clearAll()
        for text in ["https://needle.com", "needle prose", "needle@example.com"] {
            store.addText(text, sourceBundleID: "app.sender")
        }
        for index in 0..<205 { store.addFiles(["/needle/newer/\(index)"], sourceBundleID: "app.sender") }
        for (type, text) in [
            ("link", "https://needle.com"), ("text", "needle prose"), ("email", "needle@example.com")
        ] {
            for query in ["type:\(type) needle", "type:\(type) from:sender needle"] {
                let found = store.search(query, filter: .all).filter { !$0.isPinned }.compactMap(\.text)
                check(found == [text], "\(query) is found behind 205 newer files")
            }
        }
    }

    static func queriesParse() {
        // Untouched to the space: a query without an operator is the search it always was.
        for typed in queries + ["from:", "from: bob", "type:string", "type:all", "todays  news", "\"a b\""] {
            let query = ClipboardQuery(typed)
            check(query.text == typed, "\(typed) is searched as typed")
            check(query.sources.isEmpty && query.types.isEmpty && query.days.isEmpty, "\(typed) is plain")
        }
        for (typed, text) in [
            ("\"from:foo\"", "from:foo"), ("\"today\"", "today"), ("a \"type:image\"", "a type:image"),
            ("\"due today please\"", "due today please"), ("say \"today", "say \"today")
        ] {
            let query = ClipboardQuery(typed)
            check(query.text == text, "\(typed) searches for \(text)")
            check(query.sources.isEmpty && query.types.isEmpty && query.days.isEmpty, "quotes shield it")
        }
        let every = ClipboardQuery("From:Safari two  words TYPE:Image yesterday from:\"Google Chrome\" today")
        check(every.text == "two  words", "operators leave the words between them as typed")
        check(every.sources == ["Safari", "Google Chrome"], "a quoted name keeps its space")
        check(every.types == [.image] && every.days == [.yesterday, .today], "in any case, any order")
        for type in ClipboardFilter.allCases where type != .all {
            let query = ClipboardQuery("type:\(type.rawValue)")
            check(query.type(within: .all) == type && query.type(within: type) == type, "\(type) narrows")
            check(query.type(within: type == .text ? .link : .text) == nil, "and never widens the menu")
        }

        // The day after New York's clocks went forward, so yesterday was 23 hours long.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        func date(_ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 3, day: day, hour: hour))!
        }
        func created(_ typed: String) -> Range<Date>? {
            ClipboardQuery(typed).narrowing(
                now: date(9, 12), calendar: calendar, knownSources: [], appName: { _ in nil }).created
        }
        check(created("today") == date(9, 0)..<date(10, 0), "today is the calendar's")
        check(created("yesterday") == date(8, 0)..<date(9, 0), "and yesterday ends where it starts")
        check(created("today yesterday")?.isEmpty == true, "no moment is in both")
    }

    static func operatorsNarrowTheSearch(in directory: URL) {
        let store = ClipboardStore(directory: directory)
        store.maxAge = ClipboardRetention.forever.maxAge
        let calendar = Calendar.current
        let noon = calendar.startOfDay(for: Date()).addingTimeInterval(12 * 3_600)
        store.clock = { (noon, calendar) }
        func clip(_ text: String, daysAgo: Int, from app: String?, pinned: Bool = false) -> ClipboardItem {
            let date = calendar.date(byAdding: .day, value: -daysAgo, to: noon)!
            return ClipboardItem(
                id: UUID(), kind: text.hasPrefix("/") ? .file : .text, text: text, imagePath: nil,
                createdAt: date, sourceBundleID: app, pinnedAt: pinned ? date : nil)
        }
        let code = "com.microsoft.VSCode"
        let old = [
            clip("needle from long ago", daysAgo: 9, from: code),
            clip("/needle.pdf", daysAgo: 9, from: "com.apple.finder"),
            clip("needle pinned", daysAgo: 9, from: code, pinned: true),
            clip("https://needle.com", daysAgo: 1, from: "com.apple.Safari"),
            clip("needle from nowhere", daysAgo: 1, from: nil)
        ]
        // Past the memory window, and enough of them to fill the search limit many times over.
        let recent = (0..<1_100).map { clip("needle \($0)", daysAgo: 0, from: "com.apple.Terminal") }
        insert(old + recent, into: store)
        func found(_ query: String, _ filter: ClipboardFilter = .all) -> [String] {
            store.search(query, filter: filter).compactMap(\.text)
        }
        check(
            found("needle from:VSCODE") == ["needle pinned", "needle from long ago"],
            "a bundle ID matches in any case, pins lead, and 1,100 newer matches hide nothing")
        check(found("needle from:\"visual studio\"").isEmpty, "an app nobody has named does not match")
        store.appName = { $0 == code ? "Visual Studio Code" : nil }
        check(found("needle from:\"visual studio\"").count == 2, "but does by name once it has one")
        check(found("needle from:apple from:saf") == ["https://needle.com"], "every operator must hold")
        check(found("needle yesterday") == ["needle from nowhere", "https://needle.com"], "by day")
        check(found("needle yesterday from:safari", .link) == ["https://needle.com"], "with the menu")
        check(found("needle yesterday from:safari", .text).isEmpty, "which still narrows")
        check(found("type:file needle") == ["/needle.pdf"], "a typed filter reaches past the limit")
        check(found("type:file needle", .image).isEmpty, "two types at once are none")
        check(found("needle today").count == 200, "a broad query keeps its limit")
        check(found("ne from:terminal").count == 1_000, "a short query searches the resident window")
        check(found("from:vscode") == ["needle pinned"], "as does an operator on its own")
        check(found("\"needle from:vscode\"").isEmpty, "and a quoted one is only text")
        check(store.landingIndex(in: "from:vscode", filter: .all) == 0, "a typed query lands on a match")

        store.addText("needle just now", sourceBundleID: nil)
        check(found("today type:text").count == 1_000, "the memo is warm")
        store.clock = { (noon.addingTimeInterval(86_400), calendar) }
        check(found("today type:text").isEmpty, "and midnight empties today without a new copy")
        store.clock = { (noon, calendar) }

        let gone = store.search("needle from long ago", filter: .all)[0]
        check(!store.items.contains(gone), "a match can lie past the resident window")
        store.promote(gone)
        check(store.items.first?.id == gone.id, "and promoting it brings it in")
        store.remove(gone)
        store.promote(gone)
        check(!store.items.contains { $0.id == gone.id }, "but not once it has been deleted")
        store.addText("before\0needle after a NUL", sourceBundleID: nil)
        check(found("after a NUL").count == 1, "text past a NUL is searched too")
    }

    static func check(_ condition: Bool, _ label: String) {
        precondition(condition, label)
        checks += 1
    }

    static func sameResults(_ actual: [ClipboardItem], _ expected: [ClipboardItem]) -> Bool {
        actual.map(\.id) == expected.map(\.id) && actual.map(\.isPinned) == expected.map(\.isPinned)
    }

    static func compare(_ store: ClipboardStore, phase: String) {
        let all = Array(storedItems(in: store).reversed())
        let pins = store.items.filter(\.isPinned).sorted { $0.pinnedAt! < $1.pinnedAt! }
        for query in queries {
            let trimmed = query.trimmingCharacters(in: .whitespaces)
            let unpinned = (trimmed.count < 3 ? store.items : all).filter { !$0.isPinned }
            let matching = trimmed.isEmpty ? unpinned : unpinned.filter { $0.matches(trimmed) }
            let matchingPins = trimmed.isEmpty ? pins : pins.filter { $0.matches(trimmed) }
            for filter in ClipboardFilter.allCases {
                let eligible = matching.filter { item in
                    switch filter {
                    case .all: true
                    case .file: item.kind == .file
                    case .image: item.kind == .image
                    case .text, .link, .color, .email: item.kind == .text
                    }
                }
                let limited = Array(eligible.prefix(trimmed.count < 3 ? Int.max : 200))
                let expected = filter.apply(to: matchingPins + limited)
                let actual = store.search(query, filter: filter)
                precondition(sameResults(actual, expected), "\(phase): \(query) / \(filter)")
                precondition(sameResults(store.search(query, filter: filter), expected), "memo differs")
                precondition(Set(actual.map(\.id)).count == actual.count, "duplicate result")
                checks += 1
            }
        }
    }

    static func insert(_ entries: [ClipboardItem], into store: ClipboardStore) {
        withDatabase(of: store, statement: ClipboardSQL.insert) { stmt in
            for entry in entries { precondition(ClipboardSQL.insert(entry, with: stmt) == SQLITE_DONE) }
        }
        store.load()
    }

    /// The whole table, past the window `items` stops at.
    static func storedItems(in store: ClipboardStore) -> [ClipboardItem] {
        let sql = """
            SELECT id, kind, text, image_path, created_at, source_app, pinned_at FROM items ORDER BY rowid
            """
        var items: [ClipboardItem] = []
        withDatabase(of: store, statement: sql) { stmt in
            while sqlite3_step(stmt) == SQLITE_ROW { ClipboardSQL.row(stmt).map { items.append($0) } }
        }
        return items
    }

    static func withDatabase(
        of store: ClipboardStore, statement sql: String, _ body: (OpaquePointer) -> Void
    ) {
        var db: OpaquePointer?
        var stmt: OpaquePointer?
        precondition(sqlite3_open(store.dbURL.path, &db) == SQLITE_OK)
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        precondition(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
        body(stmt!)
        sqlite3_finalize(stmt)
        precondition(sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
    }
}
