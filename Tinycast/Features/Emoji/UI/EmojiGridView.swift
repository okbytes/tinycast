import SwiftUI

/// One titled run of grid cells; `start` is the flat selection index of its first cell.
struct EmojiGridSection: Identifiable {
    let title: String
    let entries: [EmojiEntry]
    let start: Int

    var id: String { title }
}

@MainActor
enum EmojiGrid {
    private struct Key: Equatable {
        let index: ObjectIdentifier
        let revision: Int
        let frequent: ObjectIdentifier
        let frequentRevision: Int
        let pinned: ObjectIdentifier
        let pinnedRevision: Int
        let query: String
        let filter: EmojiCategoryFilter
        let columns: EmojiGridColumns
    }

    // The palette recreates EmojiScreen for selection changes. Cache only immutable grid data.
    private static var memo = Memo<Key, EmojiGridLayout>()

    static func layout(
        query: String, index: EmojiIndex, frequent: FrequentEmojiStore,
        pinned: PinnedEmojiStore, filter: EmojiCategoryFilter, columns: EmojiGridColumns
    ) -> EmojiGridLayout {
        let key = Key(
            index: ObjectIdentifier(index), revision: index.revision,
            frequent: ObjectIdentifier(frequent), frequentRevision: frequent.revision,
            pinned: ObjectIdentifier(pinned), pinnedRevision: pinned.revision,
            query: query, filter: filter, columns: columns)
        return memo.value(for: key) {
            let sections = sections(
                query: query, index: index, frequent: frequent, pinned: pinned,
                filter: filter, columns: columns)
            return EmojiGridLayout(sections: sections, columns: columns)
        }
    }

    /// Ranked results while searching, otherwise pinned, frequent and catalog sections in order.
    private static func sections(
        query: String, index: EmojiIndex, frequent: FrequentEmojiStore,
        pinned: PinnedEmojiStore, filter: EmojiCategoryFilter, columns: EmojiGridColumns
    ) -> [EmojiGridSection] {
        var sections: [EmojiGridSection] = []
        var start = 0
        func append(_ title: String, _ entries: [EmojiEntry]) {
            guard !entries.isEmpty else { return }
            sections.append(EmojiGridSection(title: title, entries: entries, start: start))
            start += entries.count
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            switch filter {
            case .all:
                append("Pinned", pinned.glyphs.compactMap(index.entry(for:)))
                append("Frequently Used", frequentlyUsed(frequent, in: index, columns: columns))
                for section in index.categorySections {
                    append(section.category.title, section.entries)
                }
            case .pinned:
                append("Pinned", pinned.glyphs.compactMap(index.entry(for:)))
            case .frequentlyUsed:
                append("Frequently Used", frequentlyUsed(frequent, in: index, columns: columns))
            case .category(let category):
                if let section = index.categorySections.first(where: { $0.category == category }) {
                    append(section.category.title, section.entries)
                }
            }
        } else {
            let results = index.search(query, frequent: frequent)
            let filtered: [EmojiEntry]
            switch filter {
            case .all:
                filtered = results
            case .pinned:
                let glyphs = Set(pinned.glyphs)
                filtered = results.filter { glyphs.contains($0.glyph) }
            case .frequentlyUsed:
                let glyphs = Set(frequentlyUsed(frequent, in: index, columns: columns).map(\.glyph))
                filtered = results.filter { glyphs.contains($0.glyph) }
            case .category(let category):
                filtered = results.filter { $0.category == category }
            }
            append("Results", filtered)
        }
        return sections
    }

    /// Two rows of the latest emoji, counted over the catalog so a glyph it lacks takes no cell.
    static func frequentlyUsed(
        _ frequent: FrequentEmojiStore, in index: EmojiIndex, columns: EmojiGridColumns
    ) -> [EmojiEntry] {
        Array(frequent.records.lazy.compactMap { index.entry(for: $0.glyph) }.prefix(columns.rawValue * 2))
    }
}

/// One grid row of cells; `start` is its first cell's flat selection index.
private final class EmojiGridRow: Identifiable, Sendable {
    let id: String
    let start: Int
    let entries: ArraySlice<EmojiEntry>
    let isLastInSection: Bool

    init(id: String, start: Int, entries: ArraySlice<EmojiEntry>, isLastInSection: Bool) {
        self.id = id
        self.start = start
        self.entries = entries
        self.isLastInSection = isLastInSection
    }

    func selectedColumn(at selection: Int) -> Int? {
        guard selection >= start, selection < start + entries.count else { return nil }
        return selection - start
    }

    subscript(column: Int) -> EmojiEntry {
        entries[entries.index(entries.startIndex, offsetBy: column)]
    }
}

/// Flat render order for one query: section headers and grid rows interleaved.
private enum EmojiGridItem: Identifiable {
    case header(id: String, title: String, count: Int)
    case row(EmojiGridRow)

    var id: String {
        switch self {
        case .header(let id, _, _): return id
        case .row(let row): return row.id
        }
    }
}

struct EmojiGridLayout {
    let entries: [EmojiEntry]
    let geometry: EmojiGridGeometry
    fileprivate let columns: EmojiGridColumns
    fileprivate let items: [EmojiGridItem]
    private let sections: [EmojiGridSection]

    init(sections: [EmojiGridSection], columns: EmojiGridColumns) {
        self.sections = sections
        self.columns = columns
        entries = sections.count == 1 ? sections[0].entries : sections.flatMap(\.entries)
        geometry = EmojiGridGeometry(counts: sections.map(\.entries.count), columns: columns.rawValue)
        var items: [EmojiGridItem] = []
        for section in sections {
            items.append(
                .header(
                    id: section.id + "-header", title: section.title,
                    count: section.entries.count))
            var offset = 0
            var row = 0
            while offset < section.entries.count {
                let end = min(offset + columns.rawValue, section.entries.count)
                items.append(
                    .row(
                        EmojiGridRow(
                            id: section.id + "-row-\(row)",
                            start: section.start + offset,
                            entries: section.entries[offset..<end],
                            isLastInSection: end == section.entries.count)))
                offset = end
                row += 1
            }
        }
        self.items = items
    }

    /// The row holding the selection; IDs are section-namespaced, as frequents repeat.
    fileprivate func rowID(at selection: Int) -> String? {
        guard let section = sections.last(where: { selection >= $0.start }),
            selection - section.start < section.entries.count
        else { return nil }
        return section.id + "-row-\((selection - section.start) / columns.rawValue)"
    }

    /// First grid row; selecting into it restores the origin instead, so its header shows.
    fileprivate var firstRowID: String? { sections.first.map { $0.id + "-row-0" } }
}

struct EmojiGridView: View {
    @Environment(PaletteState.self) private var vm

    let layout: EmojiGridLayout
    /// Flat selection index across all sections, as in the list modes.
    let selection: Int
    let onSelect: (Int) -> Void
    let onActivate: () -> Void
    let onActions: (Int) -> Void

    var body: some View {
        let items = layout.items
        let selectedRowID = layout.rowID(at: selection)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        switch item {
                        case .header(_, let title, let count):
                            EmojiSectionHeader(
                                title: title, count: count, isFirst: item.id == items.first?.id)
                        case .row(let row):
                            EmojiGridRowView(
                                row: row, selectedColumn: row.selectedColumn(at: selection), columns: layout.columns,
                                onSelect: onSelect, onActivate: onActivate, onActions: onActions
                            )
                            .equatable()
                            .padding(
                                .bottom,
                                row.isLastInSection ? 0 : Theme.Spacing.md
                            )
                            .selectionFrame(item.id == selectedRowID)
                        }
                    }
                }
                .padding(.horizontal, Theme.Size.emojiGridInset)
                .padding(.top, Theme.Spacing.xs)
                .padding(.bottom, Theme.Spacing.md)
                .hideNativeScrollers()
                .scrollOriginAnchor()
            }
            .edgeDissolve()
            .thinScrollbar()
            // Snap to the origin on the first grid row so its header shows too.
            .scrollFollowsSelection(
                intent: { vm.scrollIntent }, row: selectedRowID, atOrigin: selectedRowID == layout.firstRowID, proxy: proxy
            )
        }
    }
}

/// Count trails the title without changing the shared section header used by the other screens.
private struct EmojiSectionHeader: View {
    let title: String
    let count: Int
    let isFirst: Bool

    var body: some View {
        HStack(spacing: Theme.Spacing.sm) {
            Text(title)
                .foregroundStyle(Theme.Colors.textSecondary)
            Text(count, format: .number)
                .foregroundStyle(Theme.Colors.textTertiary)
                .monospacedDigit()
            Spacer(minLength: 0)
        }
        .font(Theme.Typography.sectionHeader)
        .padding(.top, isFirst ? Theme.Spacing.xs : Theme.Spacing.emojiSectionSpacing)
        .padding(.bottom, Theme.Spacing.md)
    }
}

/// One grid row, owning all interaction for its cells. See docs/features/emoji.md#rendering.
private struct EmojiGridRowView: View, Equatable {
    let row: EmojiGridRow
    let selectedColumn: Int?
    let columns: EmojiGridColumns
    let onSelect: (Int) -> Void
    let onActivate: () -> Void
    let onActions: (Int) -> Void

    // Rows belong to one layout. The actions read the live palette, never a captured selection.
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row === rhs.row && lhs.selectedColumn == rhs.selectedColumn
    }

    @Environment(PaletteState.self) private var palette
    @State private var hoveredColumn: Int?

    private var spacing: CGFloat { Theme.Spacing.md }

    /// The palette has a fixed metric width, so cells can be square without a measuring render pass.
    private var cellSize: CGFloat {
        let count = CGFloat(columns.rawValue)
        let contentWidth = Theme.Size.panelWidth - Theme.Size.emojiGridInset * 2
        return (contentWidth - spacing * (count - 1)) / count
    }

    var body: some View {
        HStack(spacing: spacing) {
            ForEach(0..<columns.rawValue, id: \.self) { column in
                if column < row.entries.count {
                    EmojiCell(
                        glyph: row[column].display(),
                        selected: column == selectedColumn,
                        hovered: column == hoveredColumn,
                        size: cellSize
                    )
                } else {
                    // Empty trailing slots keep a partial last row aligned with the full rows.
                    Color.clear.frame(width: cellSize, height: cellSize)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        // Single tap selects; the double-tap paste rides along as a simultaneous gesture.
        .gesture(
            SpatialTapGesture().onEnded { value in
                if let column = column(at: value.location) { onSelect(row.start + column) }
            }
        )
        .simultaneousGesture(
            SpatialTapGesture(count: 2).onEnded { value in
                guard let column = column(at: value.location) else { return }
                onSelect(row.start + column)
                onActivate()
            }
        )
        .onRightClick { point in
            if let column = column(at: point) { onActions(row.start + column) }
        }
        // Column hover, gated on real pointer movement like `armedHover`.
        .onContinuousHover(coordinateSpace: .local) { phase in
            switch phase {
            case .active(let point):
                hoveredColumn = palette.hoverHighlightArmed ? column(at: point) : nil
            case .ended:
                hoveredColumn = nil
            }
        }
        .onChange(of: palette.hoverDisarmToken) { hoveredColumn = nil }
    }

    /// Point → column, rejecting the gap between cells and empty slots in a partial row.
    private func column(at point: CGPoint) -> Int? {
        guard point.x >= 0 else { return nil }
        let pitch = cellSize + spacing
        let column = Int(point.x / pitch)
        let positionInCell = point.x - CGFloat(column) * pitch
        guard column < row.entries.count, positionInCell <= cellSize else { return nil }
        return column
    }
}

/// Pure content: no gestures, overlays or hover tracking. See docs/features/emoji.md#rendering.
private struct EmojiCell: View {
    let glyph: String
    let selected: Bool
    let hovered: Bool
    let size: CGFloat

    private var fill: Color {
        if selected { return Theme.Colors.selection }
        if hovered { return Theme.Colors.rowHover }
        return Theme.Colors.emojiCell
    }

    private var glyphSize: CGFloat { min(max(size * 0.48, 30), 52) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.emojiCell, style: .continuous)
        return ZStack {
            shape.fill(fill)
            if selected {
                // A blurred duplicate keeps every colour in the glyph instead of inventing a tint.
                selectedHalo
                    .opacity(0.25)
                    .clipShape(shape)
            }
            Text(glyph)
                .font(.system(size: glyphSize))
            if selected {
                shape.strokeBorder(Theme.Colors.emojiSelectionBorder, lineWidth: 2)
                selectedHalo
                    .opacity(0.30)
                    .mask(shape.strokeBorder(lineWidth: 2))
                shape.inset(by: 2)
                    .strokeBorder(Theme.Colors.emojiInnerBorder, lineWidth: 1)
            } else if hovered {
                ZStack {
                    shape.strokeBorder(
                        Theme.Colors.emojiHoverBorder, lineWidth: 2)
                    shape.inset(by: 2)
                        .strokeBorder(Theme.Colors.emojiInnerBorder, lineWidth: 1)
                }
                .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: Theme.Duration.hover), value: hovered)
    }

    /// Oversized before blur so its multi-colour wash reaches every corner of the selected tile.
    private var selectedHalo: some View {
        Text(glyph)
            .font(.system(size: size))
            .scaleEffect(1.6)
            .blur(radius: max(16, size * 0.28))
            .saturation(2)
            .opacity(0.76)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
