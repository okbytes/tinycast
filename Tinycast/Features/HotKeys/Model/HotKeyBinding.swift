import Foundation

/// What an action is bound to. See docs/features/hotkeys.md.
enum HotKeyBinding: Hashable, Sendable, Codable {
    case combo(KeyShortcut)
    case systemOverride(KeyShortcut)
    case doubleTap(DoubleTapModifier)
    case modifier(ModifierKey)
    case doubleModifier(ModifierKey)
    case globe
    case doubleGlobe

    /// One string per keycap, so every display site renders all bindings through one path.
    @MainActor var keycaps: [String] {
        switch self {
        case .combo(let shortcut), .systemOverride(let shortcut): shortcut.keycaps
        case .doubleTap(let modifier): modifier.keycaps
        case .modifier(let key): key.keycaps
        case .doubleModifier(let key): key.modifier?.keycaps ?? ["🌐︎", "🌐︎"]
        case .globe: ["🌐︎"]
        case .doubleGlobe: ["🌐︎", "🌐︎"]
        }
    }

    var recorderPrefix: String? {
        switch self {
        case .modifier(let key): key.side.map { String($0.prefix(1)) }
        default: nil
        }
    }

    @MainActor var recorderKeycaps: [String] {
        recorderPrefix == nil ? keycaps : Array(keycaps.dropFirst())
    }

    var shortcut: KeyShortcut? {
        switch self {
        case .combo(let shortcut), .systemOverride(let shortcut): shortcut
        default: nil
        }
    }

    var usesModifierTapMonitor: Bool {
        switch self {
        case .combo, .systemOverride: false
        case .doubleTap, .modifier, .doubleModifier, .globe, .doubleGlobe: true
        }
    }

    var overridesSystemShortcut: Bool {
        if case .systemOverride = self { return true }
        return false
    }

    private var modifierKeys: Set<ModifierKey> {
        switch self {
        case .modifier(let key), .doubleModifier(let key): [key]
        case .globe, .doubleGlobe: [.globe]
        case .doubleTap(let modifier): Set(ModifierKey.allCases.filter { $0.modifier == modifier })
        case .combo, .systemOverride: []
        }
    }

    func conflicts(with other: Self) -> Bool {
        if let shortcut { return shortcut == other.shortcut }
        if self == other { return true }
        guard !modifierKeys.isDisjoint(with: other.modifierKeys) else { return false }
        switch (self, other) {
        case (.doubleTap, .doubleModifier), (.doubleModifier, .doubleTap): return true
        case (.globe, .modifier), (.modifier, .globe): return true
        case (.doubleGlobe, .doubleModifier), (.doubleModifier, .doubleGlobe): return true
        default: return false
        }
    }
}
