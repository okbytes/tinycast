import AppKit

/// The files a pasteboard names; `NSURL` reading picks a representation of its own choosing.
enum PasteboardFiles {
    /// Written by anything that still speaks the pre-UTI pasteboard.
    private static let legacyFilenames = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    /// Empty when the board names no file, so a caller falls through to text or bytes.
    static func urls(on pasteboard: NSPasteboard) -> [URL] {
        urls(on: pasteboard, limit: .max) { _ in true }
    }

    /// Filters while decoding and stops at the limit. `predicate` hears of a rejected file once.
    static func urls(
        on pasteboard: NSPasteboard, limit: Int, matching predicate: (URL) -> Bool
    ) -> [URL] {
        guard limit > 0 else { return [] }
        var matches: [URL] = []
        var hasFileURL = false
        var rejectedURLs: Set<Data> = []
        for item in pasteboard.pasteboardItems ?? [] {
            let data = item.data(forType: .fileURL)
            if let data, rejectedURLs.contains(data) { continue }
            guard let url = url(from: item, data: data) else { continue }
            hasFileURL = true
            guard predicate(url) else {
                if let data { rejectedURLs.insert(data) }
                continue
            }
            matches.append(url)
            if matches.count == limit { return matches }
        }
        // A modern flavour suppresses the fallback even when every URL was rejected.
        guard !hasFileURL,
            let paths = pasteboard.propertyList(forType: legacyFilenames) as? [String]
        else { return matches }
        var rejectedPaths: Set<String> = []
        for path in paths where !rejectedPaths.contains(path) {
            let url = URL(fileURLWithPath: path)
            guard predicate(url) else {
                rejectedPaths.insert(path)
                continue
            }
            matches.append(url)
            if matches.count == limit { return matches }
        }
        return matches
    }

    /// `public.file-url` arrives as UTF-8 data on most boards and as a string on some.
    private static func url(from item: NSPasteboardItem, data: Data?) -> URL? {
        if let data, let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL
        {
            return url
        }
        guard let string = item.string(forType: .fileURL), let url = URL(string: string),
            url.isFileURL
        else { return nil }
        return url
    }
}
