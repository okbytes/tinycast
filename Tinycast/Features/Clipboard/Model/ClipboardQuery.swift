import Foundation

/// A typed search, split into its operators and the text left over. docs/features/clipboard.md
struct ClipboardQuery: Equatable, Sendable {
    enum Day: Equatable, Sendable {
        case today
        case yesterday

        /// The calendar's own day, because the one before a clock change is not 24 hours long.
        func range(now: Date, calendar: Calendar) -> Range<Date> {
            let offset = self == .today ? 0 : -1
            let date = calendar.date(byAdding: .day, value: offset, to: now) ?? now
            return calendar.dateInterval(of: .day, for: date).map { $0.start..<$0.end } ?? date..<date
        }
    }

    /// The operators resolved to plain values, so SQLite and a row alike only have to compare.
    struct Narrowing: Equatable, Sendable {
        /// Nil admits every app, and an entry that never recorded one.
        var sources: Set<String>?
        var created: Range<Date>?

        var isEmpty: Bool { sources == nil && created == nil }

        func admits(_ item: ClipboardItem) -> Bool {
            if let created, !created.contains(item.createdAt) { return false }
            guard let sources else { return true }
            return item.sourceBundleID.map(sources.contains) ?? false
        }

        /// Identity when empty, so a plain search never pays for a copy.
        func apply(to items: [ClipboardItem]) -> [ClipboardItem] {
            isEmpty ? items : items.filter(admits)
        }
    }

    private enum Operator {
        case source(String)
        case type(ClipboardFilter)
        case day(Day)

        /// Nil without a known name and a value, which leaves `type:string` a search for itself.
        init?(_ token: Substring) {
            switch token.lowercased() {
            case "today": self = .day(.today)
            case "yesterday": self = .day(.yesterday)
            default:
                guard let colon = token.firstIndex(of: ":") else { return nil }
                let value = token[token.index(after: colon)...].trimmingCharacters(in: ["\""])
                switch token[...colon].lowercased() {
                case "from:" where !value.isEmpty: self = .source(value)
                case "type:":
                    guard let type = ClipboardFilter(rawValue: value.lowercased()), type != .all
                    else { return nil }
                    self = .type(type)
                default: return nil
                }
            }
        }
    }

    private static let markers = ["from:", "type:", "today", "yesterday"]

    let text: String
    private(set) var sources: [String] = []
    private(set) var types: [ClipboardFilter] = []
    private(set) var days: [Day] = []

    init(_ typed: String) {
        let lowered = typed.lowercased()
        guard Self.markers.contains(where: lowered.contains) else {
            text = typed
            return
        }
        var kept = ""
        var rest = typed[...]
        while !rest.isEmpty {
            let space = rest.prefix(while: \.isWhitespace)
            let token = Self.token(in: rest.dropFirst(space.count))
            rest = rest.dropFirst(space.count + token.count)
            switch Operator(token) {
            case .source(let name): sources.append(name)
            case .type(let type): types.append(type)
            case .day(let day): days.append(day)
            case nil: kept += space + Self.unshielded(token)
            }
        }
        text = kept.trimmingCharacters(in: .whitespaces)
    }

    /// The next word, run on to the closing quote when the word or its value opens with one.
    private static func token(in rest: Substring) -> Substring {
        let word = rest.prefix { !$0.isWhitespace }
        guard let open = word.firstIndex(of: "\""),
            ["", "from:", "type:"].contains(word[..<open].lowercased()),
            let close = rest[rest.index(after: open)...].firstIndex(of: "\""),
            rest[rest.index(after: close)...].first?.isWhitespace ?? true
        else { return word }
        return rest[...close]
    }

    /// Quotes come off only where they shield an operator; any others were typed to be found.
    private static func unshielded(_ token: Substring) -> Substring {
        guard token.count > 2, token.first == "\"", token.last == "\"" else { return token }
        let inside = token.dropFirst().dropLast()
        let shields = inside.split(whereSeparator: \.isWhitespace).contains { Operator($0) != nil }
        return shields ? inside : token
    }

    /// The one type that both the menu and the query allow; nil when they name different ones.
    func type(within filter: ClipboardFilter) -> ClipboardFilter? {
        guard !types.isEmpty else { return filter }
        let named = Set(types + [filter]).subtracting([.all])
        return named.count > 1 ? nil : named.first ?? .all
    }

    /// `knownSources` is every app in the history, asked for only when the query has a `from:`.
    func narrowing(
        now: Date, calendar: Calendar, knownSources: @autoclosure () -> Set<String>,
        appName: (String) -> String?
    ) -> Narrowing {
        var narrowing = Narrowing()
        if !sources.isEmpty {
            narrowing.sources = knownSources().filter { bundleID in
                let names = [bundleID, appName(bundleID)].compactMap(\.self)
                return sources.allSatisfy { source in
                    names.contains { $0.localizedCaseInsensitiveContains(source) }
                }
            }
        }
        for day in days {
            let range = day.range(now: now, calendar: calendar)
            narrowing.created = narrowing.created?.clamped(to: range) ?? range
        }
        return narrowing
    }
}
