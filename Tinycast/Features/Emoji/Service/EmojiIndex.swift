import Foundation

/// Search and browsing share one catalog order, including ties.
@MainActor
@Observable
final class EmojiIndex {
    private(set) var entries: [EmojiEntry] = []
    private(set) var categorySections: [(category: EmojiCategory, entries: [EmojiEntry])] = []

    /// `order` is the catalog index, the tie-break that keeps equal scores in catalog order.
    private struct ScoredEntry {
        var score: Int
        let order: Int
    }

    /// An entry's text folded once at load, so a keystroke folds only the query.
    private struct FoldedEntry: Sendable {
        let name: FuzzyMatch.Candidate
        let keywords: Keywords
        let asciiKeywords: Keywords

        init(_ entry: EmojiEntry) {
            name = FuzzyMatch.Candidate(entry.name)
            keywords = Keywords(
                joined: FuzzyMatch.Candidate(entry.keywords),
                list: entry.keywords.split(separator: ",").map { FuzzyMatch.Candidate(String($0)) })
            asciiKeywords = keywords.forASCIIQueries()
        }
    }

    private struct Keywords: Sendable {
        let joined: FuzzyMatch.Candidate
        let list: [FuzzyMatch.Candidate]

        // A keyword with no ASCII projection cannot match even one byte of an ASCII query.
        func forASCIIQueries() -> Self {
            guard !joined.isASCII, joined.text.utf8.elementsEqual(list.map(\.text).joined(separator: ",").utf8)
            else { return self }
            let possible = list.filter {
                $0.isASCII || $0.text.decomposedStringWithCanonicalMapping.utf8.contains { $0 < 128 }
            }
            guard possible.count < list.count else { return self }
            let text = possible.map(\.text).joined(separator: ",")
            let candidate = FuzzyMatch.Candidate(text)
            guard candidate.text.utf8.elementsEqual(text.utf8) else { return self }
            return Keywords(joined: candidate, list: possible)
        }
    }

    private struct Projection: Sendable {
        struct Span: Sendable {
            let mask: UInt64
            let range: Range<Int>
        }

        var bytes: ContiguousArray<UInt8> = []
        var spans: [Span] = []

        init(_ entries: [FoldedEntry] = []) {
            spans.reserveCapacity(entries.count)
            for entry in entries {
                let start = bytes.count
                var mask: UInt64 = 0
                for candidate in [entry.name, entry.keywords.joined] {
                    let text = candidate.isASCII ? candidate.text : candidate.text.decomposedStringWithCanonicalMapping
                    for byte in text.utf8 where byte < 128 {
                        mask |= Self.bit(byte)
                        bytes.append(byte)
                    }
                }
                spans.append(Span(mask: mask, range: start..<bytes.count))
            }
        }

        // Collisions only admit extra candidates. The full scorer still decides every match.
        static func bit(_ byte: UInt8) -> UInt64 { 1 &<< UInt64(byte & 63) }

        func admits(_ order: Int, mask: UInt64, words: [[UInt8]]) -> Bool {
            let span = spans[order]
            guard span.mask & mask == mask else { return false }
            // Words can appear in either order and can even reuse the same occurrence.
            for word in words {
                var matched = 0
                for offset in span.range where bytes[offset] == word[matched] {
                    matched += 1
                    if matched == word.count { break }
                }
                if matched != word.count { return false }
            }
            return true
        }
    }

    private struct SearchKey: Equatable {
        let query: String
        let revision: Int
        let frequentID: ObjectIdentifier
        let frequentRevision: Int
        let limit: Int
    }

    private var byGlyph: [String: EmojiEntry] = [:]
    /// Parallel to `entries`.
    private var foldedEntries: [FoldedEntry] = []
    private var projection = Projection()
    @ObservationIgnored private var searchMemo: [(key: SearchKey, results: [EmojiEntry])] = []
    /// Bumped on each load, so the key above names the catalog it scored.
    private(set) var revision = 0

    var isLoaded: Bool { !entries.isEmpty }

    /// `languages` pick which of the bundle's keyword packs join the catalog's English keywords.
    func load(_ raw: String = EmojiData.raw, languages: [String] = [], bundle: Bundle = .main) async {
        let (parsed, folded, projection) = await Task.detached(priority: .utility) {
            let parsed = EmojiCatalog.parse(raw, localized: Self.keywordPacks(for: languages, in: bundle))
            let folded = parsed.map(FoldedEntry.init)
            return (parsed, folded, Projection(folded))
        }.value
        entries = parsed
        foldedEntries = folded
        self.projection = projection
        searchMemo.removeAll()
        var grouped: [EmojiCategory: [EmojiEntry]] = [:]
        for entry in parsed { grouped[entry.category, default: []].append(entry) }
        categorySections = EmojiCategory.allCases.compactMap { category in
            grouped[category].map { (category, $0) }
        }
        byGlyph = Dictionary(parsed.map { ($0.glyph, $0) }, uniquingKeysWith: { first, _ in first })
        revision &+= 1
    }

    /// Plain files, never `.lproj`: one would switch AppKit's own text out of English.
    private nonisolated static func keywordPacks(for languages: [String], in bundle: Bundle) -> [String] {
        let urls = bundle.urls(forResourcesWithExtension: "txt", subdirectory: "EmojiKeywords") ?? []
        let byLanguage = Dictionary(
            urls.map { ($0.deletingPathExtension().lastPathComponent, $0) },
            uniquingKeysWith: { first, _ in first })
        return EmojiCatalog.keywordLanguages(available: byLanguage.keys.sorted(), preferred: languages)
            .compactMap { byLanguage[$0].flatMap { try? String(contentsOf: $0, encoding: .utf8) } }
    }

    func entry(for glyph: String) -> EmojiEntry? { byGlyph[glyph] }

    /// Ranked fuzzy matches over names and keywords; an empty query returns nothing.
    func search(_ query: String, frequent: FrequentEmojiStore, limit: Int = 320) -> [EmojiEntry] {
        let trimmed = FuzzyMatch.normalized(query).trimmingCharacters(in: .whitespacesAndNewlines)
        var unwrapped = trimmed
        if trimmed.first == ":" {
            let body = trimmed.dropFirst()
            let shortcode = body.last == ":" ? body.dropLast() : body
            if !shortcode.isEmpty { unwrapped = shortcode.replacingOccurrences(of: "_", with: " ") }
        }
        let words = unwrapped.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty, limit > 0 else { return [] }
        let key = SearchKey(
            query: words.joined(separator: " "), revision: revision, frequentID: ObjectIdentifier(frequent),
            frequentRevision: frequent.revision, limit: limit)
        if let last = searchMemo.last, last.key == key { return last.results }
        if let hit = searchMemo.lastIndex(where: { $0.key == key }) {
            let cached = searchMemo.remove(at: hit)
            searchMemo.append(cached)
            return cached.results
        }

        let query = FuzzyMatch.Query(normalized: key.query)
        let terms = words.count > 1 ? words.map(FuzzyMatch.Query.init(normalized:)) : []
        var scored = scores(query, terms: terms)
        if scored.isEmpty, !terms.isEmpty {
            scored = fallback(terms)
        }
        let entries = entries
        let frequentGlyphs = frequent.top(Self.frecencyLimit)
        if !frequentGlyphs.isEmpty {
            let weights = Dictionary(
                frequentGlyphs.enumerated().map { ($0.element, Self.frecencyLimit - $0.offset) },
                uniquingKeysWith: max)
            for index in scored.indices {
                let glyph = entries[scored[index].order].glyph
                scored[index].score += weights[glyph] ?? 0
            }
        }
        scored.sort { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
        let results = scored.prefix(limit).map { entries[$0.order] }
        if searchMemo.count == Self.memoLimit { searchMemo.removeFirst() }
        searchMemo.append((key, results))
        return results
    }

    private func scores(
        _ query: FuzzyMatch.Query, terms: [FuzzyMatch.Query], wordStartsOnly: Bool = false
    ) -> [ScoredEntry] {
        let words = query.isASCII ? (terms.isEmpty ? [query] : terms).map { Array($0.text.utf8) } : []
        let mask = words.reduce(UInt64(0)) { mask, word in
            word.reduce(mask) { $0 | Projection.bit($1) }
        }
        let projection = projection
        let folded = foldedEntries
        var scored: [ScoredEntry] = []
        for order in folded.indices {
            guard words.isEmpty || projection.admits(order, mask: mask, words: words),
                let score = Self.textScore(query, terms: terms, folded: folded[order], wordStartsOnly: wordStartsOnly)
            else { continue }
            scored.append(ScoredEntry(score: score, order: order))
        }
        return scored
    }

    private static let stopwords: Set<String> = [
        "i", "me", "my", "am", "is", "are", "was", "be", "to", "the", "a", "an", "in", "on",
        "of", "for", "at", "by", "with", "so", "very", "too", "really", "just", "it", "this",
        "that", "you", "your", "we", "our", "feeling", "feel", "time", "mode", "vibe"
    ]

    private func fallback(_ terms: [FuzzyMatch.Query]) -> [ScoredEntry] {
        let content = terms.filter { !Self.stopwords.contains($0.text) }
        // Keep explicit multiword searches strict unless a filler word was removed.
        guard content.count < terms.count else { return [] }
        var totals: [Int: Int] = [:]
        for word in content {
            for hit in scores(word, terms: [], wordStartsOnly: true) {
                totals[hit.order, default: 0] += hit.score
            }
        }
        return totals.map { ScoredEntry(score: $0.value, order: $0.key) }
    }

    /// Just under half a tier, so an equal-quality name match always wins.
    private static let keywordPenalty = 500
    private static let frecencyLimit = 100
    private static let memoLimit = 8
    /// A complete leading name word: above an exact keyword, below the exact name.
    private static let leadingWordScore = 95_000
    /// Scattered query words rank below every literal phrase, name-only words first.
    private static let nameWordsScore = 60_000
    private static let mixedWordsScore = 50_000

    private static func textScore(
        _ query: FuzzyMatch.Query, terms: [FuzzyMatch.Query], folded: FoldedEntry, wordStartsOnly: Bool
    ) -> Int? {
        let keywords = query.isASCII ? folded.asciiKeywords : folded.keywords
        var nameOnly = true
        for term in terms where !FuzzyMatch.containsWordStart(term, in: folded.name) {
            guard !term.text.contains(","), FuzzyMatch.containsWordStart(term, in: keywords.joined)
            else { return nil }
            nameOnly = false
        }

        func match(_ candidate: FuzzyMatch.Candidate) -> FuzzyMatch.Match? {
            guard let hit = FuzzyMatch.match(query, candidate: candidate) else { return nil }
            if wordStartsOnly, hit.tier == .substring || hit.tier == .subsequence { return nil }
            return hit
        }
        let nameMatch = match(folded.name)
        if nameMatch?.tier == .exact { return nameMatch?.score }
        var best = nameMatch?.score
        if let nameMatch, nameMatch.tier == .prefix,
            let next = folded.name.text.dropFirst(nameMatch.queryLength).first,
            !next.isLetter && !next.isNumber
        {
            best = leadingWordScore - nameMatch.candidateLength
        }
        if !terms.isEmpty {
            let ordered = nameMatch?.tier == .subsequence ? nameMatch?.score ?? 0 : 0
            best = max(best ?? Int.min, (nameOnly ? nameWordsScore : mixedWordsScore) + ordered)
        }
        guard !keywords.list.isEmpty, FuzzyMatch.score(query, candidate: keywords.joined) != nil
        else { return best }
        for keyword in keywords.list {
            guard let match = match(keyword) else { continue }
            best = max(best ?? Int.min, min(match.score, leadingWordScore) - keywordPenalty)
            if match.tier == .exact { break }
        }
        return best
    }
}
