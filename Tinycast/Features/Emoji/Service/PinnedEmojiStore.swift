import Foundation

/// Ordered user favorites, persisted separately from learned usage so neither can rewrite the other.
@MainActor
@Observable
final class PinnedEmojiStore {
    /// The catalog is currently smaller; this only bounds a malformed or hand-edited file.
    private static let cap = 3_000

    private let file: JSONFile<[String]>
    @ObservationIgnored private var writeProtected = false
    private(set) var glyphs: [String]
    private(set) var revision = 0
    @ObservationIgnored var onPersistenceFailure: (() -> Void)?

    init(fileURL: URL = AppPaths.applicationSupport().appendingPathComponent("emoji-pinned.json")) {
        file = JSONFile(url: fileURL)
        switch file.load() {
        case .loaded(let decoded):
            glyphs = Self.normalized(decoded)
        case .missing, .damaged:
            glyphs = []
        case .unreadable:
            writeProtected = true
            glyphs = []
        }
    }

    func toggle(_ glyph: String) {
        guard !glyph.isEmpty else { return }
        if let index = glyphs.firstIndex(of: glyph) {
            glyphs.remove(at: index)
        } else {
            glyphs.append(glyph)
        }
        didChange()
    }

    /// Restores authored pins from a backup, preserving order while dropping invalid duplicates.
    func replace(_ imported: [String]) {
        glyphs = Self.normalized(imported)
        didChange()
    }

    /// The caller names the neighbour: a stored pin the catalog cannot show is not one.
    func swap(_ glyph: String, with other: String) {
        guard let source = glyphs.firstIndex(of: glyph),
            let destination = glyphs.firstIndex(of: other)
        else { return }
        glyphs.swapAt(source, destination)
        didChange()
    }

    private func didChange() {
        revision &+= 1
        guard !writeProtected else {
            onPersistenceFailure?()
            return
        }
        do {
            try file.save(glyphs)
        } catch {
            onPersistenceFailure?()
        }
    }

    private static func normalized(_ glyphs: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(min(glyphs.count, cap))
        for glyph in glyphs where !glyph.isEmpty && seen.insert(glyph).inserted {
            result.append(glyph)
            if result.count == cap { break }
        }
        return result
    }
}
