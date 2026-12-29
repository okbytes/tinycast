import SwiftUI

/// A single keycap, for the places a key is the content; a chord beside a label is `ShortcutHint`.
struct KeyCapChip: View {
    struct Label: View {
        let text: String
        var prefix: String?
        var spacing: CGFloat = Theme.Spacing.xxs

        var body: some View {
            if let prefix {
                HStack(spacing: spacing) {
                    Text(prefix).textScale(.secondary)
                    Text(text)
                }
            } else {
                Text(text)
            }
        }
    }

    /// Sanctioned cap sizes, so a bigger or smaller one is a named choice, not a stray frame.
    enum Scale {
        case compact
        case standard
        case hero

        var side: CGFloat {
            switch self {
            case .compact: Theme.Size.compactKeyCap
            case .standard: Theme.Size.keyCap
            case .hero: Theme.Size.heroKeyCap
            }
        }

        @MainActor
        var font: Font {
            switch self {
            case .compact: Theme.Typography.compactKeyCap
            case .standard: Theme.Typography.keyCap
            case .hero: Theme.Typography.heroKeyCap
            }
        }
    }

    let text: String
    var scale: Scale = .standard
    var prefix: String?

    /// "↵" falls back to another face that seats high, so nudge it render-only.
    static let returnGlyphDrop: CGFloat = 1.1

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.keyCap, style: .continuous)
        Label(text: text, prefix: prefix, spacing: Theme.Spacing.xxs)
            .font(scale.font)
            .foregroundStyle(Theme.Colors.textSecondary)
            .offset(y: text == "↵" ? Self.returnGlyphDrop : 0)
            .padding(.horizontal, Theme.Spacing.xs)
            .frame(minWidth: scale.side, minHeight: scale.side)
            .background(shape.fill(Theme.Colors.controlSurface))
    }
}

/// A chord as macOS menus set one: bare glyphs, one column each, quieter than what they trigger.
struct ShortcutHint: View {
    let keys: [String]

    init(_ keys: [String]) { self.keys = keys }

    /// One glyph per key, which is how every chord literal in the app is written.
    init(_ chord: String) { keys = chord.map(String.init) }

    var body: some View {
        HStack(spacing: Theme.Size.hairline) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key).offset(y: key == "↵" ? KeyCapChip.returnGlyphDrop : 0)
            }
        }
        .font(Theme.Typography.shortcut)
        .foregroundStyle(Theme.Colors.textTertiary)
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(keys.joined(separator: " "))
    }
}
