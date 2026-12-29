import Foundation

@main
struct RankingTest {
    @MainActor
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tinycast-ranking-\(UUID().uuidString)", isDirectory: true)
        let fileURL = folder.appending(path: "ranking.json")

        var clock = Date(timeIntervalSince1970: 2_000_000_000)
        let store = LauncherRankingStore(fileURL: fileURL) { clock }
        var failures = 0

        func check(_ description: String, _ condition: @autoclosure () -> Bool) {
            if condition() {
                print("PASS  \(description)")
            } else {
                print("FAIL  \(description)")
                failures += 1
            }
        }

        func usage(_ key: String) -> LauncherUsage { store.snapshot().usage(for: key) }
        func near(_ value: Double, _ expected: Double) -> Bool { abs(value - expected) < 0.001 }
        let day: TimeInterval = 86_400

        // MARK: - The query fold

        check("a term trims surrounding whitespace", LauncherRankingStore.normalize(" wha \n") == "wha")
        check("a term folds case", LauncherRankingStore.normalize("WhA") == "wha")
        check("a term folds diacritics", LauncherRankingStore.normalize("Café") == "cafe")
        // Matching folds width, so learning must too, or an IME's picks land in an unread bucket.
        check("a term folds full-width input", LauncherRankingStore.normalize("ｃａｆｅ") == "cafe")
        check("a term is stored as the ranking reads it", LauncherRankingStore.normalize("微信") == "wei xin")
        check(
            "a term folds without a locale",
            LauncherRankingStore.normalize("I") == "i"
                && LauncherRankingStore.normalize("I")
                    != "I".folding(options: [.caseInsensitive], locale: Locale(identifier: "tr_TR"))
        )

        // MARK: - Frecency

        let safari = "com.apple.Safari"
        check("an unvisited entry reads as never used", usage(safari) == .unused)
        check("an empty store says so", store.isEmpty)
        store.visit(itemKey: safari, query: "saf")
        check("one visit scores 101", near(usage(safari).frecency, 101))
        check("…and is remembered", store.hasRanking(for: safari) && !store.isEmpty)
        clock += 10 * day
        check("ten days halve it", near(usage(safari).frecency, 50.5))
        store.visit(itemKey: safari, query: nil)
        check("a visit adds 100 to what is left", near(usage(safari).frecency, 150.5))
        clock += 200 * day
        check("a long silence floors it at 1", usage(safari).frecency == 1)

        let order = [0.0, 3, 30].map { offset -> Bool in
            let early = LauncherVisit(anchor: clock + 5 * day, openedAt: clock, searchTerms: [])
            let late = LauncherVisit(anchor: clock + 6 * day, openedAt: clock, searchTerms: [])
            let at = clock + offset * day
            let a = LauncherRankingStore.usage(of: early, at: at).frecency
            let b = LauncherRankingStore.usage(of: late, at: at).frecency
            return offset < 5 ? b > a : a == b
        }
        check("a later anchor stays ahead until both floor", order.allSatisfy { $0 })

        // MARK: - Search terms

        let slack = "com.tinyspeck.slackmacgap"
        store.visit(itemKey: slack, query: " Sa ")
        check("a visit keeps its folded term", usage(slack).searchTerms == ["sa"])
        for term in ["sl", "slack", "sa", "s"] { store.visit(itemKey: slack, query: term) }
        check("only the newest three distinct terms stay", usage(slack).searchTerms == ["slack", "sa", "s"])
        store.visit(itemKey: slack, query: "")
        store.visit(itemKey: slack, query: String(repeating: "x", count: 65))
        check(
            "an empty or pasted query leaves the terms alone",
            usage(slack).searchTerms == ["slack", "sa", "s"])
        clock += 18 * day
        check("terms stop counting after seventeen days", usage(slack).searchTerms.isEmpty)
        check("…while the score still does", usage(slack).frecency > 1)
        store.visit(itemKey: slack, query: "sl")
        check("a fresh open brings the terms back", usage(slack).searchTerms == ["sa", "s", "sl"])

        // MARK: - Persistence

        await store.flush()
        let reloaded = LauncherRankingStore(fileURL: fileURL) { clock }
        let folderAttributes = try FileManager.default.attributesOfItem(atPath: folder.path)
        let fileAttributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        check("a new storage directory is private", folderAttributes[.posixPermissions] as? Int == 0o700)
        check("a published ranking is private", fileAttributes[.posixPermissions] as? Int == 0o600)
        check("a visit survives a relaunch", reloaded.visits[slack] == store.visits[slack])
        check("an entry whose score has floored is pruned on load", !reloaded.hasRanking(for: safari))
        check("…the live one stays", reloaded.hasRanking(for: slack))

        let revision = store.revision
        store.reset(itemKey: slack)
        check("a reset forgets one entry", !store.hasRanking(for: slack))
        check("…and moves the revision", store.revision != revision)
        let unchanged = store.revision
        store.reset(itemKey: "missing")
        check("resetting nothing leaves the revision", store.revision == unchanged)
        store.visit(itemKey: "a", query: nil)
        store.visit(itemKey: "b", query: nil)
        store.resetAll()
        check("reset all empties the table", store.isEmpty)

        store.replace([
            "kept": LauncherVisit(anchor: clock + day, openedAt: clock, searchTerms: ["k"]),
            "stale": LauncherVisit(anchor: clock - day, openedAt: clock - 90 * day, searchTerms: []),
            "": LauncherVisit(anchor: clock + day, openedAt: clock, searchTerms: [])
        ])
        check("an import keeps only live, keyed entries", Array(store.visits.keys) == ["kept"])

        await store.flush()

        let visit = LauncherVisit(anchor: clock + day, openedAt: clock, searchTerms: ["term"])
        store.replace(Dictionary(uniqueKeysWithValues: (0..<20_000).map { ("item-\($0)", visit) }))
        try await Task.sleep(for: .milliseconds(1))
        store.resetAll()
        store.flushForTermination()
        let empty = Data("{}".utf8)
        check("the termination flush writes the reset immediately", (try? Data(contentsOf: fileURL)) == empty)
        try await Task.sleep(for: .milliseconds(800))
        check("an earlier large save cannot undo the reset", (try? Data(contentsOf: fileURL)) == empty)

        let retryURL = folder.appending(path: "retry.json")
        let retry = LauncherRankingStore(fileURL: retryURL) { clock }
        try FileManager.default.createDirectory(at: retryURL, withIntermediateDirectories: false)
        var failed = false
        retry.onPersistenceFailure = { failed = true }
        retry.visit(itemKey: "retry", query: nil)
        retry.flushForTermination()
        check("a failed termination save is reported", failed)
        try FileManager.default.removeItem(at: retryURL)
        retry.flushForTermination()
        let retried = LauncherRankingStore(fileURL: retryURL) { clock }
        check("a failed termination save remains dirty", retried.hasRanking(for: "retry"))

        // Damaged JSON is quarantined instead of silently overwritten on next visit.
        let truncated = Data("{\"kept\":".utf8)
        try truncated.write(to: fileURL)
        let damagedStore = LauncherRankingStore(fileURL: fileURL) { clock }
        check("damaged ranking starts empty", damagedStore.isEmpty)
        let damagedURL = URL(fileURLWithPath: fileURL.path + ".damaged")
        check(
            "damaged bytes are preserved beside the file",
            (try? Data(contentsOf: damagedURL)) == truncated)

        let second = Data("another broken document".utf8)
        try second.write(to: fileURL)
        let recovery = JSONFile<[String: LauncherVisit]>(url: fileURL)
        _ = recovery.load()
        let numbered = folder.appending(path: "ranking.json.damaged-1")
        check("a previous recovery file survives a second quarantine", (try? Data(contentsOf: damagedURL)) == truncated)
        check("new damaged bytes get a fresh recovery name", (try? Data(contentsOf: numbered)) == second)
        let directoryURL = folder.appending(path: "other.json.damaged", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: false)
        let marker = directoryURL.appending(path: "keep")
        try second.write(to: marker)
        let other = folder.appending(path: "other.json")
        try truncated.write(to: other)
        _ = LauncherRankingStore(fileURL: other)
        check("a populated recovery directory stays intact", (try? Data(contentsOf: marker)) == second)
        let sibling = folder.appending(path: "other.json.damaged-1")
        check("quarantine skips an occupied directory", (try? Data(contentsOf: sibling)) == truncated)

        try truncated.write(to: fileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let protected = LauncherRankingStore(fileURL: fileURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        protected.visit(itemKey: "later", query: nil)
        protected.flushForTermination()
        await protected.flush()
        check("a failed quarantine blocks later writes", (try? Data(contentsOf: fileURL)) == truncated)

        let link = folder.appending(path: "link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder.appending(path: "missing"))
        let linked = LauncherRankingStore(fileURL: link)
        linked.visit(itemKey: "later", query: nil)
        linked.flushForTermination()
        await linked.flush()
        check("a dangling link stays intact", (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)

        // Unreadable JSON must never be overwritten during the session.
        let validBytes = Data("{\"keep\":true}".utf8)
        try? validBytes.write(to: fileURL)
        chmod(fileURL.path, 0)
        let unreadableStore = LauncherRankingStore(fileURL: fileURL) { clock }
        var reportedUnreadable = false
        unreadableStore.onPersistenceFailure = { reportedUnreadable = true }
        unreadableStore.visit(itemKey: "new", query: "n")
        await unreadableStore.flush()
        chmod(fileURL.path, 0o600)
        check("unreadable ranking reports persistence failure", reportedUnreadable)
        check(
            "unreadable ranking file stays intact on disk",
            (try? Data(contentsOf: fileURL)) == validBytes)

        try FileManager.default.removeItem(at: folder)

        print(failures == 0 ? "\nALL PASSED" : "\n\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
