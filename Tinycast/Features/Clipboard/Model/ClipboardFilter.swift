import Foundation

/// The clipboard list's type filter. See docs/features/clipboard.md#type-filter.
enum ClipboardFilter: String, CaseIterable, Sendable {
    case all
    case text
    case image
    case file
    case color
    case link
    case email

    var title: String {
        switch self {
        case .all: return "All Types"
        case .text: return "Text Only"
        case .image: return "Images Only"
        case .file: return "Files Only"
        case .color: return "Colors Only"
        case .link: return "Links Only"
        case .email: return "Emails Only"
        }
    }

    /// Also the header button's glyph, so it states the active filter without opening the menu.
    var systemImage: String {
        switch self {
        case .all: return "list.bullet"
        case .text: return "textformat"
        case .image: return "photo"
        case .file: return "doc"
        case .color: return "eyedropper"
        case .link: return "link"
        case .email: return "at"
        }
    }

    /// What an empty list says, so a filter hiding every entry explains itself.
    var emptyMessage: String {
        switch self {
        case .all: return "Clipboard history is empty"
        case .text: return "No text in clipboard history"
        case .image: return "No images in clipboard history"
        case .file: return "No files in clipboard history"
        case .color: return "No colors in clipboard history"
        case .link: return "No links in clipboard history"
        case .email: return "No email addresses in clipboard history"
        }
    }

    /// The kinds are exclusive: a copied URL is a link rather than a narrower kind of text.
    func matches(_ item: ClipboardItem) -> Bool {
        switch self {
        case .all: return true
        case .image: return item.kind == .image
        case .file: return item.kind == .file
        case .text: return item.textForm == .plain
        case .color: return item.textForm == .color
        case .link: return item.textForm == .link
        case .email: return item.textForm == .email
        }
    }

    /// Identity for `all`, so an unfiltered list never pays for a copy.
    func apply(to items: [ClipboardItem]) -> [ClipboardItem] {
        self == .all ? items : items.filter(matches)
    }
}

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

extension ClipboardItem {
    /// What a text entry holds; `Kind` says how an entry is stored, this says what it is.
    enum TextForm: Sendable {
        case plain
        case color
        case link
        case email
    }

    /// The parsed colour a `.color` entry states, or nil for every other entry.
    var colorValue: ColorValue? {
        guard kind == .text, let text else { return nil }
        return ColorValue.parse(text)
    }

    /// Derived and never persisted, so reclassifying is a code change rather than a migration.
    var textForm: TextForm? {
        guard kind == .text, let text else { return nil }
        return Self.classify(text)
    }

    /// A link or an address is one short token, so anything longer is prose by definition.
    private static let detectionLimit = 2048

    /// A scheme-less link needs a TLD people actually copy, or every `report.pdf` reads as one.
    private static let commonTopLevelDomains: Set<String> = [
        "com", "org", "net", "edu", "gov", "io", "co", "ai", "app", "dev", "me", "info", "biz",
        "xyz", "tv", "ly", "gg", "to", "uk", "us", "eu", "de", "fr", "es", "it", "nl", "se", "no",
        "fi", "dk", "ch", "at", "be", "ie", "cz", "ru", "ua", "tr", "cn", "jp", "kr", "hk", "sg",
        "au", "nz", "ca", "mx", "br", "ar", "za"
    ]

    private static func classify(_ text: String) -> TextForm {
        // `utf8.count` is O(1); `count` would walk graphemes across a multi-MB copy.
        guard text.utf8.count <= detectionLimit else { return .plain }
        let token = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return .plain }
        // Before the whitespace reject: `rgb(255, 87, 51)` is one value written with spaces.
        if ColorValue.parse(token) != nil { return .color }
        guard !token.contains(where: \.isWhitespace) else { return .plain }
        if let form = schemeForm(of: token) { return form }
        if isAddress(token) { return .email }
        return isBareDomain(token) ? .link : .plain
    }

    /// `mailto:` is an address; any other `scheme://` is a link, so `vscode://` needs no allowlist.
    private static func schemeForm(of token: String) -> TextForm? {
        if token.range(of: "mailto:", options: [.caseInsensitive, .anchored]) != nil {
            return .email
        }
        guard let separator = token.range(of: "://") else { return nil }
        let scheme = token[token.startIndex..<separator.lowerBound]
        guard !scheme.isEmpty,
            scheme.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "+" || $0 == "-" || $0 == ".") })
        else { return nil }
        return .link
    }

    /// `local@domain.tld`: one `@`, a non-empty local part, and a host-shaped domain.
    private static func isAddress(_ token: String) -> Bool {
        let parts = token.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        return topLevelLabel(of: parts[1]) != nil
    }

    /// A heuristic, and deliberately so: its worst case files a row under the wrong type.
    private static func isBareDomain(_ token: String) -> Bool {
        let host = token.prefix { !"/?#:".contains($0) }
        if host.range(of: "www.", options: [.caseInsensitive, .anchored]) != nil { return true }
        // Hosts are canonically lower case, which is what keeps `Safari.app` out of the links.
        guard !host.contains(where: \.isUppercase), let tld = topLevelLabel(of: host) else {
            return false
        }
        return commonTopLevelDomains.contains(String(tld))
    }

    /// Nil unless every label is one, which rejects `@apple.com` before it reads as a domain.
    private static func topLevelLabel(of host: Substring) -> Substring? {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy(isHostLabel), let tld = labels.last,
            tld.count >= 2, tld.allSatisfy({ $0.isASCII && $0.isLetter })
        else { return nil }
        return tld
    }

    private static func isHostLabel(_ label: Substring) -> Bool {
        !label.isEmpty && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
    }
}
