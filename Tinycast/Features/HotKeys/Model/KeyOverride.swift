/// What Caps Lock holds; tapped alone it is Escape. See docs/features/key-remap.md.
enum CapsLockOverride: String, CaseIterable, Identifiable, Sendable {
    case off, control, option, command

    var id: Self { self }
}

/// The chord Right Command or Right Option holds instead of its own modifier.
enum ModifierOverride: String, CaseIterable, Identifiable, Sendable {
    case off, hyperWithShift, hyper, meh

    /// The single glyph Hyper shortcuts collapse to.
    static let hyperGlyph = "✦"

    var id: Self { self }

    /// Nil when this isn't Hyper at all.
    var hyperIncludesShift: Bool? {
        switch self {
        case .hyperWithShift: true
        case .hyper: false
        case .off, .meh: nil
        }
    }

    /// Hyper is one role however it is spelled, so ✦ always means a single chord.
    func sharesRole(with other: Self) -> Bool {
        switch self {
        case .off: false
        case .meh: other == .meh
        case .hyper, .hyperWithShift: other.hyperIncludesShift != nil
        }
    }
}
