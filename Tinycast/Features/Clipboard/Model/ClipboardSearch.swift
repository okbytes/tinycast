import Foundation

/// One search as it runs: what its operators and the menu came to, and the text left over.
struct ClipboardSearch {
    let text: String
    let filter: ClipboardFilter
    let narrowing: ClipboardQuery.Narrowing

    /// The most unpinned rows any one query answers with.
    static let limit = 200
    /// Trigram FTS cannot match fewer characters than it indexes.
    var isTooShortToIndex: Bool { text.count < 3 }
    /// The text as one quoted FTS phrase, so nothing in it reads as query syntax.
    var phrase: String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
}
