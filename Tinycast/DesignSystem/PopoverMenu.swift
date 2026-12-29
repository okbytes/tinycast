import SwiftUI

/// A menu row's leading glyph: a symbol, or an app icon from `IconCache`.
enum PopoverMenuIcon: Equatable {
    case symbol(String)
    case file(path: String)
    /// No glyph and no slot: a run of rows under one repeated icon says more without it.
    case blank

    /// A paste row's glyph: the target app's icon when known, else a generic symbol.
    static func paste(_ target: PasteTarget?, fallback: String) -> PopoverMenuIcon {
        guard let path = target?.iconPath else { return .symbol(fallback) }
        return .file(path: path)
    }
}

/// One menu row; both the render path and the key handlers address rows through these.
struct PopoverMenuItem {
    let title: String
    let icon: PopoverMenuIcon
    let isEnabled: Bool
    var sectionTitle: String?
    var startsSection: Bool
    /// The choice in force, in a menu that picks one.
    var isCurrent = false
    var shortcut: String?
    /// A value the row states rather than a chord it runs — what a "Copy as" row copies.
    var detail: String?
    /// Destructive rows (delete) tint their icon + label red, matching the native menu convention.
    var isDestructive: Bool = false
    let action: () -> Void

    /// What the keyboard and pointer may land on; a disabled row only states itself.
    var isSelectable: Bool { isEnabled }

    init(
        title: String, icon: PopoverMenuIcon, isEnabled: Bool = true,
        sectionTitle: String? = nil, startsSection: Bool = false, shortcut: String? = nil,
        detail: String? = nil, isDestructive: Bool = false, action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.isEnabled = isEnabled
        self.sectionTitle = sectionTitle
        self.startsSection = startsSection
        self.shortcut = shortcut
        self.detail = detail
        self.isDestructive = isDestructive
        self.action = action
    }

    init(
        title: String, systemImage: String, isEnabled: Bool = true,
        sectionTitle: String? = nil, startsSection: Bool = false, shortcut: String? = nil,
        isDestructive: Bool = false, action: @escaping () -> Void
    ) {
        self.init(
            title: title, icon: .symbol(systemImage), isEnabled: isEnabled,
            sectionTitle: sectionTitle, startsSection: startsSection, shortcut: shortcut,
            isDestructive: isDestructive, action: action)
    }
}

/// A menu's header and rows, built once and consumed by render and keyboard alike.
struct PopoverMenuContent {
    var header: String?
    let items: [PopoverMenuItem]
}

/// The palette's own menu, hosted by `MenuPanelController` in a window of its own.
struct PopoverMenu: View {
    enum Attachment {
        case none
        case bottomTrailing
    }

    struct Search {
        enum Placement {
            case top
            case bottom
        }

        let placeholder: String
        let placement: Placement
    }

    struct SurfaceShape: Shape {
        let attachment: Attachment
        let radius: CGFloat
        let attachedRadius: CGFloat

        func path(in rect: CGRect) -> Path {
            UnevenRoundedRectangle(
                topLeadingRadius: radius,
                bottomLeadingRadius: radius,
                bottomTrailingRadius: attachment == .bottomTrailing ? attachedRadius : radius,
                topTrailingRadius: radius,
                style: .continuous
            ).path(in: rect)
        }
    }

    var header: String?
    let items: [PopoverMenuItem]
    @Binding var selection: Int
    /// Fixed, never intrinsic: a width tracking the longest row would jitter as rows change.
    var width: CGFloat?
    let onActivate: (Int) -> Void
    var attachment = Attachment.none
    let search: Search

    /// The palette arms this only once the pointer has moved of its own accord.
    @Environment(PaletteState.self) private var palette
    @Environment(\.displayScale) private var displayScale
    @FocusState private var searchFocused: Bool
    /// Set by the pointer so the reveal can tell its own move from a keyboard one.
    @State private var pointerSelection: Int?

    private var listInset: CGFloat { Theme.Spacing.md }
    /// One device pixel: a point-wide rule reads heavy against the glass.
    private var hairline: CGFloat { 1 / displayScale }
    var body: some View {
        let shape = SurfaceShape(
            attachment: attachment, radius: Theme.Radius.menuPanel,
            attachedRadius: Theme.Radius.menuAttached)
        surfaceContent
            .frame(width: width ?? Theme.Size.actionMenuWidth)
            .glassEffect(.regular, in: shape)
    }

    private var surfaceContent: some View {
        VStack(spacing: 0) {
            if search.placement == .top {
                searchField
                searchSeparator
            }
            menuContent
            if search.placement == .bottom {
                searchSeparator
                searchField
            }
        }
    }

    @ViewBuilder
    private var menuContent: some View {
        if items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if let header {
                    headerLabel(header)
                    Color.clear.frame(height: Theme.Size.menuRowSpacing)
                }
                Text("No Results")
                    .font(Theme.Typography.menuRow)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .frame(maxWidth: .infinity)
                    .frame(height: Theme.Size.menuRowHeight)
            }
            .padding(listInset)
        } else {
            rows
        }
    }

    private var searchField: some View {
        @Bindable var palette = palette
        let placeholder = search.placeholder
        // A row's own columns, so what is typed lines up with the titles it narrows.
        return HStack(spacing: Theme.Spacing.md) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.Colors.textSecondary)
                .frame(width: Theme.Size.menuIcon)
                .accessibilityHidden(true)
            TextField("", text: $palette.menuQuery)
                .textFieldStyle(.plain)
                .foregroundStyle(Theme.Colors.textPrimary)
                .tint(Theme.Colors.textPrimary)
                .focused($searchFocused)
                .lineLimit(1)
                .background(alignment: .leading) {
                    if palette.menuQuery.isEmpty {
                        Text(placeholder)
                            .foregroundStyle(Theme.Colors.textTertiary)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(placeholder)
                .onAppear { searchFocused = true }
        }
        .font(Theme.Typography.menuRow)
        .padding(.horizontal, listInset + Theme.Spacing.md)
        .frame(height: Theme.Size.menuRowHeight)
        .offset(y: search.placement == .bottom ? -Theme.Spacing.xxs / 2 : 0)
        .padding(.vertical, Theme.Spacing.xxs / 2)
    }

    private var searchSeparator: some View {
        Rectangle()
            .fill(Theme.Colors.separator)
            .frame(height: hairline)
            .accessibilityHidden(true)
    }

    private func headerLabel(_ text: String) -> some View {
        Text(text)
            .font(Theme.Typography.sectionHeader)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(height: Theme.Size.menuSectionHeader, alignment: .leading)
            .padding(.horizontal, Theme.Spacing.lg)
            .padding(.top, Theme.Spacing.xs)
            .padding(.bottom, Theme.Spacing.xs / 2)
    }

    /// The title and rows move as one surface, while row IDs still drive keyboard reveal.
    private var rows: some View {
        let extent = listExtent
        return ScrollViewReader { proxy in
            ScrollView {
                // Lazy: a model menu runs to hundreds of rows, and only the viewport's are ever seen.
                LazyVStack(alignment: .leading, spacing: 0) {
                    // Index-as-id is stable: a menu's rows never reorder while it is open.
                    ForEach(items.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 0) {
                            // Inside the first row's target, so revealing that row brings the title.
                            if index == 0, let header {
                                headerLabel(header)
                                Color.clear.frame(height: Theme.Size.menuRowSpacing)
                            }
                            rowBoundary(before: index)
                            VStack(alignment: .leading, spacing: 0) {
                                if let sectionTitle = items[index].sectionTitle {
                                    sectionLabel(sectionTitle, isFirst: index == 0)
                                }
                                PopoverMenuRow(
                                    item: items[index],
                                    selected: index == selection && items[index].isSelectable
                                ) {
                                    onActivate(index)
                                }
                            }
                            .onContinuousHover { if case .active = $0 { hover(index) } }
                        }
                        .id(index)
                    }
                }
                .padding(.horizontal, listInset)
            }
            // A margin, not padding: a revealed end row keeps its inset instead of meeting the edge.
            .contentMargins(.vertical, listInset, for: .scrollContent)
            .frame(height: extent.viewport + listInset * 2)
            // `never`, not `hidden`: hidden still lets AppKit claim the scroller's gutter.
            .scrollIndicators(.never)
            .scrollBounceBehavior(extent.content > extent.viewport ? .always : .basedOnSize)
            // The hosting view outlives a presentation, so a fresh one must not inherit the offset.
            .id(palette.menuPresentationToken)
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
            .onChange(of: selection) {
                let byPointer = pointerSelection == selection
                pointerSelection = nil
                guard !byPointer else { return }
                proxy.scrollTo(selection)
            }
        }
    }

    @ViewBuilder
    private func rowBoundary(before index: Int) -> some View {
        if index > 0, items[index].startsSection {
            Rectangle()
                .fill(Theme.Colors.separator)
                .frame(height: hairline)
                .padding(.horizontal, Theme.Spacing.md)
                // The list inset, so a row sits as far from this hairline as from the search one.
                .padding(.vertical, listInset)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else if index > 0 {
            Color.clear.frame(height: Theme.Size.menuRowSpacing)
        }
    }

    /// Exact, not measured; a capped viewport ends mid-row, never on a separator or section title.
    private var listExtent: (content: CGFloat, viewport: CGFloat) {
        let rowHeight = Theme.Size.menuRowHeight
        let visibleRows =
            search.placement == .top ? Theme.Size.headerMenuVisibleRows : Theme.Size.menuVisibleRows
        // Rounded: a half-row of an odd pitch lands the glass edge on a half pixel.
        let capacity =
            (visibleRows * (rowHeight + Theme.Size.menuRowSpacing)).rounded() + headerExtent
        var offset = headerExtent
        var fold: CGFloat = 0
        for (index, item) in items.enumerated() {
            if index > 0 {
                offset += item.startsSection ? listInset * 2 + hairline : Theme.Size.menuRowSpacing
            }
            if item.sectionTitle != nil {
                offset += Theme.Size.menuSectionHeader + Theme.Spacing.xxs
                if index > 0 { offset += Theme.Spacing.md }
            }
            let midRow = (offset + rowHeight / 2).rounded(.down)
            if midRow <= capacity { fold = midRow }
            offset += rowHeight
        }
        return (offset, offset > capacity ? fold : offset)
    }

    private var headerExtent: CGFloat {
        guard header != nil else { return 0 }
        return Theme.Size.menuSectionHeader + Theme.Spacing.xs * 1.5
            + Theme.Size.menuRowSpacing
    }

    /// Tighter below than above, so a header belongs to the rows under it, not between two groups.
    private func sectionLabel(_ title: String, isFirst: Bool) -> some View {
        Text(title)
            .font(Theme.Typography.sectionHeader)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(
                maxWidth: .infinity, minHeight: Theme.Size.menuSectionHeader,
                maxHeight: Theme.Size.menuSectionHeader, alignment: .leading
            )
            // `md`, matching a row's own inset, so header and icon share one edge.
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.top, isFirst ? 0 : Theme.Spacing.md)
            .padding(.bottom, Theme.Spacing.xxs)
    }

    /// Armed only once the pointer has moved of its own accord, so a scroll past it lights nothing.
    private func hover(_ index: Int) {
        guard palette.hoverHighlightArmed, items[index].isSelectable, index != selection else {
            return
        }
        pointerSelection = index
        selection = index
    }
}

/// One menu row; highlight is selection-driven, so only one row is ever active.
private struct PopoverMenuRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let item: PopoverMenuItem
    let selected: Bool
    let onActivate: () -> Void

    var body: some View {
        Button(action: onActivate) {
            HStack(spacing: Theme.Spacing.md) {
                switch item.icon {
                case .blank:
                    EmptyView()
                case .symbol(let name):
                    Image(systemName: SystemSymbolName.outlined(name, isDark: colorScheme == .dark))
                        .font(
                            .system(
                                size: Theme.Typography.menuSymbolSize,
                                weight: Theme.Typography.menuSymbolWeight)
                        )
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(
                            item.isDestructive ? Color.red : Theme.Colors.menuSymbol
                        )
                        .frame(width: Theme.Size.menuIcon, height: Theme.Size.menuIcon)
                case .file(let path):
                    MenuFileIcon(path: path)
                }
                Text(item.title)
                    .font(Theme.Typography.menuRow)
                    .foregroundStyle(item.isDestructive ? Color.red : Color.primary)
                    .lineLimit(1)
                Spacer(minLength: Theme.Spacing.sm)
                if let detail = item.detail {
                    Text(detail)
                        // Smaller than the title it trails: a stated value, not a second label.
                        .font(Theme.Typography.keyCap)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        // A notation opens with what identifies it, so the tail is what can go.
                        .truncationMode(.tail)
                }
                if let shortcut = item.shortcut { ShortcutHint(shortcut) }
                if item.isCurrent {
                    Image(systemName: "checkmark")
                        .font(Theme.Typography.disclosure)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .accessibilityLabel("Current")
                }
            }
            .padding(.horizontal, Theme.Spacing.md)
            // Stated, not padded: the height maths above counts rows, so a row is one exact height.
            .frame(
                maxWidth: .infinity, minHeight: Theme.Size.menuRowHeight,
                maxHeight: Theme.Size.menuRowHeight, alignment: .leading
            )
            .contentShape(Rectangle())
            .rowHighlight(selected: selected, radius: Theme.Radius.menuRow)
            .opacity(item.isEnabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
        .disabled(!item.isSelectable)
    }
}

/// A menu row's app icon, seeded warm so the paste target paints on the first frame.
struct MenuFileIcon: View {
    let path: String
    @State private var image: NSImage?

    init(path: String) {
        self.path = path
        _image = State(initialValue: IconCache.cached(forFile: path))
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable()
            } else {
                Color.clear
            }
        }
        .frame(width: Theme.Size.menuIcon, height: Theme.Size.menuIcon)
        .task(id: IconRequest(path)) {
            guard image == nil else { return }
            image = await IconCache.loadAsync(forFile: path)
        }
    }
}
