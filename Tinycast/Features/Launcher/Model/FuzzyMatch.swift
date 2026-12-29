import Foundation

enum FuzzyMatch {
    enum Tier: Sendable {
        case exact
        case prefix
        case wordStart
        case substring
        case subsequence
    }

    struct Match: Sendable {
        let tier: Tier
        let queryLength: Int
        let candidateLength: Int
        /// The subsequence walk's raw bonus total, and 0 for every literal tier.
        let spread: Int

        /// One ordering across every tier, for a caller ranking a single field.
        var score: Int {
            switch tier {
            case .exact: 100_000
            case .prefix: 90_000 - candidateLength
            case .wordStart: 80_000 - candidateLength
            case .substring: 70_000 - candidateLength
            case .subsequence: spread
            }
        }
    }

    /// A query folded once, so ranking doesn't re-fold it for every candidate field.
    struct Query: Sendable {
        let text: String
        let isASCII: Bool
        /// Folded once too: the subsequence pass needs random access on every candidate.
        fileprivate let characters: [Character]
        var isEmpty: Bool { text.isEmpty }

        init(_ raw: String) {
            self.init(normalized: FuzzyMatch.normalized(raw))
        }

        init(normalized text: String) {
            self.text = text
            characters = Array(text)
            isASCII = canMatchBytes(text, length: characters.count)
        }
    }

    /// A candidate folded once, for an index that matches the same text against every query.
    struct Candidate: Sendable {
        let text: String
        fileprivate let length: Int
        let isASCII: Bool

        init(_ raw: String) {
            text = FuzzyMatch.normalized(raw)
            length = text.count
            isASCII = canMatchBytes(text, length: length)
        }
    }

    // A non-ASCII scalar takes multiple bytes, and CR can combine with LF into one Character.
    private static func canMatchBytes(_ text: String, length: Int) -> Bool {
        length == text.utf8.count && !text.utf8.contains(13)
    }

    /// The tier a query hits a candidate at, and how tightly it landed.
    static func match(_ query: Query, candidate: String) -> Match? {
        match(query, candidate: Candidate(candidate))
    }

    static func match(_ query: Query, candidate: Candidate) -> Match? {
        var q = query.text
        var c = candidate.text
        let length = candidate.length
        guard !q.isEmpty else {
            return Match(tier: .exact, queryLength: 0, candidateLength: length, spread: 0)
        }
        if query.isASCII && candidate.isASCII {
            return q.withUTF8 { bytes in c.withUTF8 { asciiMatch(bytes, $0) } }
        }

        if c == q {
            return Match(
                tier: .exact, queryLength: query.characters.count, candidateLength: length,
                spread: 0)
        }
        if c.hasPrefix(q) {
            return Match(
                tier: .prefix, queryLength: query.characters.count, candidateLength: length,
                spread: 0)
        }
        if let range = c.range(of: q) {
            return Match(
                tier: isWordStart(c, range.lowerBound) ? .wordStart : .substring,
                queryLength: query.characters.count, candidateLength: length, spread: 0)
        }
        guard let spread = subsequenceScore(query.characters, c) else { return nil }
        return Match(
            tier: .subsequence, queryLength: query.characters.count, candidateLength: length,
            spread: spread)
    }

    /// Unlike the literal tier, this accepts a later boundary after a mid-word occurrence.
    static func containsWordStart(_ term: Query, in candidate: Candidate) -> Bool {
        var q = term.text
        var c = candidate.text
        guard !q.isEmpty else { return false }
        if term.isASCII && candidate.isASCII {
            return q.withUTF8 { bytes in
                c.withUTF8 { text in
                    for index in text.indices where text[index] == bytes[0] {
                        if isWordStart(text, index), matchesLiteral(bytes, text, at: index) { return true }
                    }
                    return false
                }
            }
        }
        var start = c.startIndex
        while let range = c.range(of: q, range: start..<c.endIndex) {
            if isWordStart(c, range.lowerBound) { return true }
            start = c.index(after: range.lowerBound)
        }
        return false
    }

    private typealias Bytes = UnsafeBufferPointer<UInt8>

    private static func isWordStart(_ text: Bytes, _ index: Int) -> Bool {
        guard index > 0 else { return true }
        switch text[index - 1] {
        case 48...57, 65...90, 97...122: return false
        default: return true
        }
    }

    private static func matchesLiteral(_ query: Bytes, _ text: Bytes, at start: Int) -> Bool {
        guard query.count <= text.count - start else { return false }
        for offset in 1..<query.count where text[start + offset] != query[offset] { return false }
        return true
    }

    private static func asciiMatch(_ query: Bytes, _ text: Bytes) -> Match? {
        guard query.count <= text.count else { return nil }
        var matched = 0
        var previous = -2
        var run = 0
        var spread = 0
        for index in text.indices {
            let byte = text[index]
            // A later literal outranks even a complete greedy subsequence.
            if byte == query[0], matchesLiteral(query, text, at: index) {
                let tier: Tier
                if index == 0 {
                    tier = query.count == text.count ? .exact : .prefix
                } else {
                    tier = isWordStart(text, index) ? .wordStart : .substring
                }
                return Match(tier: tier, queryLength: query.count, candidateLength: text.count, spread: 0)
            }
            guard matched < query.count, byte == query[matched] else { continue }
            run = index == previous + 1 ? run + 1 : 0
            spread += 1 + 3 * run
            if index == 0 {
                spread += 12
            } else if isWordStart(text, index) {
                spread += 8
            }
            previous = index
            matched += 1
        }
        guard matched == query.count else { return nil }
        return Match(tier: .subsequence, queryLength: matched, candidateLength: text.count, spread: spread)
    }

    /// Score-only form, for callers that rank one field and don't band by match strength.
    static func score(_ query: Query, candidate: String) -> Int? {
        match(query, candidate: candidate)?.score
    }

    static func score(_ query: Query, candidate: Candidate) -> Int? {
        match(query, candidate: candidate)?.score
    }

    /// The one fold every search shares: matching, learned-ranking keys and dedup all call it.
    static func normalized(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: { $0.value >= 0xAD }) else {
            return value.lowercased()
        }
        // Composed first, so a Korean or Vietnamese IME's decomposed input folds like typed text.
        let composed = value.precomposedStringWithCanonicalMapping
        let scalars = composed.unicodeScalars.filter { $0.properties.generalCategory != .format }
        return String(String.UnicodeScalarView(scalars)).folding(options: folding, locale: nil)
    }

    /// Locale-independent: a Turkish fold maps "I" to "ı" and orphans every stored key.
    static let folding: String.CompareOptions = [
        .caseInsensitive, .diacriticInsensitive, .widthInsensitive
    ]

    private static func isWordStart(_ s: String, _ index: String.Index) -> Bool {
        if index == s.startIndex { return true }
        let before = s[s.index(before: index)]
        return !before.isLetter && !before.isNumber
    }

    /// Walks in place, carrying the previous character: `Array(c)` was an allocation per keystroke.
    private static func subsequenceScore(_ q: [Character], _ c: String) -> Int? {
        var qi = 0
        var score = 0
        var run = 0
        var prev = -2
        var ci = 0
        var previous: Character?
        for ch in c {
            if qi < q.count, ch == q[qi] {
                var bonus = 1
                if ci == prev + 1 {
                    run += 1
                    bonus += run * 3
                } else {
                    run = 0
                }
                if ci == 0 {
                    bonus += 12
                } else if let previous, !previous.isLetter, !previous.isNumber {
                    bonus += 8
                }
                score += bonus
                prev = ci
                qi += 1
                if qi == q.count { break }
            }
            previous = ch
            ci += 1
        }
        guard qi == q.count else { return nil }
        return score
    }
}
