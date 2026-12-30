import AppKit
import QuartzCore
import SwiftUI

/// Launcher items as a table in one `Form` row, reusing native AppKit cells as it scrolls.
struct LauncherItemsTable: NSViewRepresentable {
    let entries: [AppEntry]
    let isEnabled: Bool
    let visibility: VisibilityStore
    let aliases: AliasStore
    let hotKeys: HotKeyManager
    /// The open recorder's bounds in this view's space; nil while nothing is recording.
    @Binding var recorderFrame: CGRect?

    /// Leave a little of the Form's edge inset at the first and last rows.
    static let tableOverhang: CGFloat = 10
    static let rowHeight: CGFloat = 45

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let table = HostedRowsTableView()
        table.headerView = nil
        table.style = .plain
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.focusRingType = .none
        table.refusesFirstResponder = true
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("item"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        context.coordinator.table = table
        let container = OverhangingTableView(table: table, overhang: Self.tableOverhang)
        context.coordinator.container = container
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        context.coordinator.show(self)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.dismantle()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        let rows = CGFloat(entries.count) * Self.rowHeight
        return CGSize(
            width: proposal.width ?? nsView.frame.width,
            height: max(0, rows - 2 * Self.tableOverhang))
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        fileprivate weak var table: NSTableView?
        fileprivate weak var container: NSView?
        private var list: LauncherItemsTable?
        private var entries: [AppEntry] = []
        private var isObserving = false
        private var isDismantled = false
        private var scrollObserver: NotificationToken?
        private var frameObserver: NotificationToken?
        private weak var recordingCell: LauncherItemCellView?
        private var recordingActionForTable: HotKeyAction?

        fileprivate func show(_ list: LauncherItemsTable) {
            let idsChanged = !entries.elementsEqual(list.entries) { $0.id == $1.id }
            self.list = list
            entries = list.entries
            guard let table else { return }
            if !isObserving {
                isObserving = true
                observeStores()
            }
            if idsChanged {
                commitActiveAliasIfNeeded()
                table.reloadData()
                syncRecorderAnchor()
                return
            }
            refreshVisibleCells()
        }

        fileprivate func dismantle() {
            isDismantled = true
            commitActiveAliasIfNeeded()
            cancelOwnedRecording()
        }

        func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let list, row >= 0, row < entries.count else { return nil }
            let reused = tableView.makeView(withIdentifier: LauncherItemCellView.reuseID, owner: nil)
            let cell = reused as? LauncherItemCellView ?? LauncherItemCellView(frame: .zero)
            cell.coordinator = self
            configure(cell, row: row, list: list)
            return cell
        }

        func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
            guard let cell = rowView.view(atColumn: 0) as? LauncherItemCellView else { return }
            cell.commitEditingIfFocused()
            guard cell === recordingCell else { return }
            cancelOwnedRecording()
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        fileprivate func commitAlias(_ text: String, forKey key: String) {
            list?.aliases.setAlias(text, for: key)
        }

        fileprivate func setVisible(_ visible: Bool, for entry: AppEntry) {
            list?.visibility.setItemVisible(visible, for: entry)
        }

        @discardableResult
        fileprivate func toggleRecording(for action: HotKeyAction, in cell: LauncherItemCellView) -> Bool {
            guard !isDismantled, let list, let table, let container else { return false }
            let hotKeys = list.hotKeys
            if hotKeys.recordingAction == action {
                if recordingActionForTable == action {
                    cancelOwnedRecording()
                } else {
                    cell.clearActiveRecorder(in: hotKeys)
                    releaseRecorderTracking()
                    hotKeys.recordingAction = nil
                }
                let row = table.row(for: cell)
                if row >= 0, row < entries.count { configure(cell, row: row, list: list) }
                return true
            }
            guard list.isEnabled else { return false }
            let row = table.row(for: cell)
            guard row >= 0, row < entries.count, entries[row].hotKeyAction == action else { return false }
            if visibleRowRange(in: table)?.contains(row) != true {
                table.scrollRowToVisible(row)
                table.layoutSubtreeIfNeeded()
                guard visibleRowRange(in: table)?.contains(row) == true else { return false }
            }
            guard let activeCell = table.view(atColumn: 0, row: row, makeIfNecessary: false)
                as? LauncherItemCellView
            else { return false }
            let previousCell = recordingCell
            if let previousCell, previousCell !== activeCell {
                previousCell.clearActiveRecorder(in: hotKeys)
            }
            recordingCell = activeCell
            recordingActionForTable = action
            hotKeys.recordingAction = action
            guard hotKeys.recordingAction == action else {
                releaseRecorderTracking()
                return false
            }
            if let previousCell, previousCell !== activeCell {
                let previousRow = table.row(for: previousCell)
                if previousRow >= 0, previousRow < entries.count {
                    configure(previousCell, row: previousRow, list: list)
                }
            }
            configure(activeCell, row: row, list: list)
            startRecorderTracking()
            publish(activeCell.recorderFrame(in: container))
            return true
        }

        fileprivate func clearBinding(for action: HotKeyAction) {
            list?.hotKeys.setBinding(nil, for: action)
        }

        fileprivate func focusAlias(relativeTo cell: LauncherItemCellView, offset: Int) -> Bool {
            guard let table else { return false }
            let row = table.row(for: cell) + offset
            guard row >= 0, row < table.numberOfRows else { return false }
            table.scrollRowToVisible(row)
            table.layoutSubtreeIfNeeded()
            let next = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? LauncherItemCellView
            return next?.focusAlias(selectAll: true) ?? false
        }

        private func observeStores() {
            guard !isDismantled, list != nil else { return }
            withObservationTracking { [weak self] in
                guard let self, let list = self.list else { return }
                _ = IconCache.style.generation
                _ = list.visibility.revision
                _ = list.aliases.revision
                _ = list.hotKeys.revision
                _ = list.hotKeys.recordingAction
                _ = list.hotKeys.systemTap.unavailable
                _ = list.hotKeys.modifierTapMonitor.needsAccessibility
                self.refreshVisibleCells()
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.isDismantled else { return }
                    self.observeStores()
                }
            }
        }

        private func visibleRowRange(in table: NSTableView) -> Range<Int>? {
            let visible = table.rows(in: table.visibleRect)
            guard visible.location >= 0, visible.length > 0 else { return nil }
            let upper = min(entries.count, visible.location + visible.length)
            guard visible.location < upper else { return nil }
            return visible.location..<upper
        }

        private func refreshVisibleCells() {
            guard let table, let list else { return }
            // Enumerate all available rows, including AppKit's offscreen prepared buffer.
            table.enumerateAvailableRowViews { rowView, row in
                guard row >= 0, row < entries.count,
                    let cell = rowView.view(atColumn: 0) as? LauncherItemCellView
                else { return }
                configure(cell, row: row, list: list)
            }
            syncRecorderAnchor()
        }

        private func configure(_ cell: LauncherItemCellView, row: Int, list: LauncherItemsTable) {
            let entry = entries[row]
            let isVisible = list.visibility.isItemVisible(entry)
            let alias = list.aliases.alias(for: entry.preferenceKey) ?? ""
            let action = entry.hotKeyAction
            let binding = action.flatMap { list.hotKeys.binding(for: $0) }
            let isRecording = action != nil && list.hotKeys.recordingAction == action
            let failure = binding == nil ? nil : action.flatMap { list.hotKeys.registrationFailure(for: $0) }

            cell.configure(
                entry: entry, showsDivider: row > 0, isEnabled: list.isEnabled,
                isVisible: isVisible, alias: alias, action: action, binding: binding,
                isRecording: isRecording, failure: failure, hotKeys: list.hotKeys)
        }

        private func commitActiveAliasIfNeeded() {
            guard let table else { return }
            table.enumerateAvailableRowViews { rowView, _ in
                let cell = rowView.view(atColumn: 0) as? LauncherItemCellView
                cell?.commitEditingIfFocused()
            }
        }

        private func syncRecorderAnchor() {
            guard let table, let container, let list else { return }
            guard let recordingAction = list.hotKeys.recordingAction else {
                releaseRecorderTracking()
                return
            }
            guard list.isEnabled else {
                if recordingActionForTable == recordingAction {
                    cancelOwnedRecording()
                } else {
                    releaseRecorderTracking()
                }
                return
            }
            if let cell = recordingCell, recordingActionForTable == recordingAction {
                let row = table.row(for: cell)
                if row >= 0, row < entries.count,
                    entries[row].hotKeyAction == recordingAction,
                    visibleRowRange(in: table)?.contains(row) == true
                {
                    startRecorderTracking()
                    publish(cell.recorderFrame(in: container))
                    return
                }
            }
            if let rows = visibleRowRange(in: table) {
                for row in rows where entries[row].hotKeyAction == recordingAction {
                    if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? LauncherItemCellView {
                        recordingCell = cell
                        recordingActionForTable = recordingAction
                        startRecorderTracking()
                        publish(cell.recorderFrame(in: container))
                        return
                    }
                }
            }
            if recordingActionForTable == recordingAction {
                cancelOwnedRecording()
            } else {
                releaseRecorderTracking()
            }
        }

        private func cancelOwnedRecording() {
            let ownedAction = recordingActionForTable
            if let cell = recordingCell, let list {
                cell.clearActiveRecorder(in: list.hotKeys)
            }
            releaseRecorderTracking()
            if let ownedAction, let list, list.hotKeys.recordingAction == ownedAction {
                list.hotKeys.recordingAction = nil
            }
        }

        private func releaseRecorderTracking() {
            recordingCell = nil
            recordingActionForTable = nil
            stopRecorderTracking()
            publish(nil)
        }

        private func startRecorderTracking() {
            guard let table, let container else { return }
            let center = NotificationCenter.default
            if scrollObserver == nil, let clipView = table.enclosingScrollView?.contentView {
                clipView.postsBoundsChangedNotifications = true
                let token = center.addObserver(
                    forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.updateRecorderFrame() }
                }
                scrollObserver = NotificationToken(token, center: center)
            }
            if frameObserver == nil {
                container.postsFrameChangedNotifications = true
                let frameToken = center.addObserver(
                    forName: NSView.frameDidChangeNotification, object: container, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.updateRecorderFrame() }
                }
                frameObserver = NotificationToken(frameToken, center: center)
            }
        }

        private func stopRecorderTracking() {
            scrollObserver = nil
            frameObserver = nil
        }

        private func updateRecorderFrame() {
            guard !isDismantled, let table, let container else { return }
            guard let cell = recordingCell else {
                if recordingActionForTable != nil { cancelOwnedRecording() }
                return
            }
            let row = table.row(for: cell)
            guard row >= 0, visibleRowRange(in: table)?.contains(row) == true else {
                cancelOwnedRecording()
                return
            }
            publish(cell.recorderFrame(in: container))
        }

        private func publish(_ frame: CGRect?) {
            guard let list, list.recorderFrame != frame else { return }
            list.recorderFrame = frame
        }
    }
}

/// Hangs the table into the `Form` row's padding: negative padding doesn't move an AppKit view.
private final class OverhangingTableView: NSView {
    private let table: NSTableView
    private let overhang: CGFloat

    init(table: NSTableView, overhang: CGFloat) {
        self.table = table
        self.overhang = overhang
        super.init(frame: .zero)
        addSubview(table)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let target = bounds.insetBy(dx: 0, dy: -overhang)
        // Skip redundant frame writes that AppKit's scroll layout triggers with the same size.
        if table.frame != target { table.frame = target }
    }
}

/// Hands every click to the hosted row; a table otherwise claims clicks that miss an `NSControl`.
private final class HostedRowsTableView: NSTableView {
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        true
    }
}

/// Native AppKit row: no per-row `NSHostingView`, no Auto Layout constraints, zero scroll hitching.
private final class LauncherItemCellView: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("launcherItem")
    weak var coordinator: LauncherItemsTable.Coordinator?

    private let divider = NSView()
    private let iconContainer = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(wrappingLabelWithString: "")
    private let aliasWell = AliasWellView()
    private let shortcutWell = ShortcutWellView()
    private let checkbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let checkboxSize: NSSize

    private var currentEntry: AppEntry?
    private var appliedEnabled = true
    private var appliedVisible = true
    private var iconKey = ""
    private var iconStyleGeneration = -1
    private var iconTask: Task<Void, Never>?
    private var measuredTitle = ""
    private var measuredTitleWidth: CGFloat = -1
    private var measuredTitleHeight: CGFloat = 17

    override init(frame frameRect: NSRect) {
        checkboxSize = checkbox.fittingSize
        super.init(frame: frameRect)
        identifier = Self.reuseID
        wantsLayer = true

        divider.wantsLayer = true
        addSubview(divider)

        iconContainer.wantsLayer = true
        iconContainer.layer?.cornerRadius = Theme.Radius.row
        iconContainer.layer?.cornerCurve = .continuous
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityElement(false)
        iconContainer.addSubview(iconView)
        addSubview(iconContainer)

        titleLabel.maximumNumberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.usesSingleLineMode = false
        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize)
        titleLabel.textColor = .labelColor
        titleLabel.isEditable = false
        titleLabel.isSelectable = false
        titleLabel.drawsBackground = false
        titleLabel.isBezeled = false
        addSubview(titleLabel)

        aliasWell.onCommit = { [weak self] key, text in
            self?.coordinator?.commitAlias(text, forKey: key)
        }
        aliasWell.onTab = { [weak self] isBacktab in
            guard let self, let coordinator = self.coordinator else { return false }
            return coordinator.focusAlias(relativeTo: self, offset: isBacktab ? -1 : 1)
        }
        addSubview(aliasWell)

        shortcutWell.onToggleRecord = { [weak self] action in
            guard let self, let coordinator = self.coordinator else { return false }
            return coordinator.toggleRecording(for: action, in: self)
        }
        shortcutWell.onClear = { [weak self] action in
            self?.coordinator?.clearBinding(for: action)
        }
        addSubview(shortcutWell)

        checkbox.title = ""
        checkbox.target = self
        checkbox.action = #selector(checkboxChanged)
        checkbox.toolTip = "Show in launcher. Its shortcut works either way."
        addSubview(checkbox)

        applyAppearanceColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    isolated deinit {
        iconTask?.cancel()
    }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        currentEntry = nil
        iconTask?.cancel()
        iconTask = nil
        iconKey = ""
        iconStyleGeneration = -1
        iconView.image = nil
        aliasWell.endEditingAndCommitIfNeeded()
        aliasWell.resetHover()
        shortcutWell.resetHover()
        shortcutWell.clearActiveRecorder()
    }

    override func layout() {
        super.layout()
        let w = bounds.width
        let dividerH = Theme.Size.hairline
        divider.frame = NSRect(x: 0, y: 0, width: w, height: dividerH)

        let contentY = dividerH
        let contentH = bounds.height - dividerH
        let iconSize = SettingsListMetrics.iconSize
        let iconRect = NSRect(
            x: 0, y: contentY + ((contentH - iconSize) / 2).rounded(),
            width: iconSize, height: iconSize)
        iconContainer.frame = iconRect
        iconView.frame = iconContainer.bounds

        let cbX = w - checkboxSize.width
        checkbox.frame = NSRect(
            x: cbX, y: contentY + ((contentH - checkboxSize.height) / 2).rounded(),
            width: checkboxSize.width, height: checkboxSize.height)

        let wellH: CGFloat = 24
        let wellY = contentY + ((contentH - wellH) / 2).rounded()
        let recW = Theme.Size.shortcutRecorder
        let recX = cbX - Theme.Spacing.lg - recW
        shortcutWell.frame = NSRect(x: recX, y: wellY, width: recW, height: wellH)

        let aliasW = Theme.Size.aliasField
        let aliasX = recX - Theme.Spacing.lg - aliasW
        aliasWell.frame = NSRect(x: aliasX, y: wellY, width: aliasW, height: wellH)

        // `NSTextField` adds 2pt horizontal padding; match SwiftUI's leading text edge.
        let fieldPad: CGFloat = 2
        let titleX = iconSize + Theme.Spacing.lg
        let titleW = max(0, aliasX - Theme.Spacing.lg - titleX)
        let titleH = titleHeight(for: titleW)
        titleLabel.frame = NSRect(
            x: titleX - fieldPad, y: contentY + ((contentH - titleH) / 2).rounded(),
            width: titleW + fieldPad * 2, height: titleH)
    }

    func configure(
        entry: AppEntry, showsDivider: Bool, isEnabled: Bool, isVisible: Bool, alias: String,
        action: HotKeyAction?, binding: HotKeyBinding?, isRecording: Bool, failure: String?,
        hotKeys: HotKeyManager
    ) {
        currentEntry = entry
        if divider.isHidden == showsDivider { divider.isHidden = !showsDivider }

        if titleLabel.stringValue != entry.name {
            titleLabel.stringValue = entry.name
            measuredTitleWidth = -1
            checkbox.setAccessibilityLabel("Show \(entry.name) in launcher")
            needsLayout = true
        }
        if appliedEnabled != isEnabled {
            appliedEnabled = isEnabled
            titleLabel.textColor = isEnabled ? .labelColor : .disabledControlTextColor
            checkbox.isEnabled = isEnabled
        }
        if appliedVisible != isVisible {
            appliedVisible = isVisible
            let labelAlpha: CGFloat = isVisible ? 1 : 0.45
            iconContainer.alphaValue = labelAlpha
            titleLabel.alphaValue = labelAlpha
        }

        configureIcon(for: entry)

        aliasWell.configure(
            key: entry.preferenceKey, name: entry.name, alias: alias, isEnabled: isEnabled)

        shortcutWell.configure(
            action: action, binding: binding, isRecording: isRecording, failure: failure,
            isEnabled: isEnabled, hotKeys: hotKeys)

        let targetState: NSControl.StateValue = isVisible ? .on : .off
        if checkbox.state != targetState { checkbox.state = targetState }
    }

    func focusAlias(selectAll: Bool) -> Bool {
        aliasWell.beginEditing(selectAll: selectAll)
    }

    func commitEditingIfFocused() {
        aliasWell.endEditingAndCommitIfNeeded()
    }

    func clearActiveRecorder(in hotKeys: HotKeyManager) {
        hotKeys.capture.clearActiveRecorderView(shortcutWell)
    }

    func recorderFrame(in container: NSView) -> CGRect {
        shortcutWell.convert(shortcutWell.bounds, to: container)
    }

    private func configureIcon(for entry: AppEntry) {
        let styleGen = IconCache.style.generation
        guard entry.iconKey != iconKey || styleGen != iconStyleGeneration else { return }
        iconTask?.cancel()
        iconTask = nil
        iconKey = entry.iconKey
        iconStyleGeneration = styleGen

        if let warm = IconCache.cached(entry.iconSource, fileURL: entry.url) {
            iconView.image = warm
            updateIconPlaceholder(hasImage: true)
            return
        }
        iconView.image = nil
        updateIconPlaceholder(hasImage: false)
        let source = entry.iconSource
        let url = entry.url
        let expectedKey = iconKey
        let expectedGen = styleGen
        iconTask = Task { @MainActor [weak self] in
            let image = await IconCache.loadAsync(source, fileURL: url)
            guard !Task.isCancelled, let self,
                self.iconKey == expectedKey, self.iconStyleGeneration == expectedGen
            else { return }
            self.iconView.image = image
            self.updateIconPlaceholder(hasImage: image != nil)
        }
    }

    private func updateIconPlaceholder(hasImage: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if hasImage {
            iconContainer.layer?.backgroundColor = NSColor.clear.cgColor
        } else {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                iconContainer.layer?.backgroundColor = NSColor(Theme.Colors.iconPlaceholder).cgColor
            }
        }
        CATransaction.commit()
    }

    private func applyAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            divider.layer?.backgroundColor = NSColor.separatorColor.cgColor
            if iconView.image == nil {
                iconContainer.layer?.backgroundColor = NSColor(Theme.Colors.iconPlaceholder).cgColor
            }
        }
    }

    private func titleHeight(for width: CGFloat) -> CGFloat {
        let text = titleLabel.stringValue
        if text == measuredTitle, abs(width - measuredTitleWidth) < 0.5 {
            return measuredTitleHeight
        }
        measuredTitle = text
        measuredTitleWidth = width
        let measured = titleLabel.cell?.cellSize(
            forBounds: NSRect(x: 0, y: 0, width: max(1, width), height: 40)
        ).height ?? 17
        measuredTitleHeight = min(38, ceil(measured))
        return measuredTitleHeight
    }

    @objc private func checkboxChanged() {
        guard let entry = currentEntry else { return }
        let visible = checkbox.state == .on
        appliedVisible = visible
        let alpha: CGFloat = visible ? 1 : 0.45
        iconContainer.alphaValue = alpha
        titleLabel.alphaValue = alpha
        coordinator?.setVisible(visible, for: entry)
    }
}

/// Shared rounded well geometry for alias and shortcut controls; lit on hover, focus or value.
private class SettingsWellView: NSView {
    static let horizontalInset: CGFloat = Theme.Spacing.sm + 1
    static let clearButtonSize: CGFloat = 14

    var isHovered = false
    var isWellLit = false
    var isWellFocused = false

    private var appliedLit: Bool?
    private var appliedFocused: Bool?
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Theme.Radius.menu
        layer?.cornerCurve = .continuous
        layer?.borderWidth = Theme.Size.hairline
        layer?.masksToBounds = true
        installTrackingArea()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        appliedLit = nil
        appliedFocused = nil
        applyWellAppearance(animated: false)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        hoverDidChange()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        hoverDidChange()
    }

    func hoverDidChange() {
        applyWellAppearance(animated: true)
    }

    func resetHover() {
        guard isHovered else { return }
        isHovered = false
        applyWellAppearance(animated: false)
    }

    func applyWellAppearance(animated: Bool) {
        guard appliedLit != isWellLit || appliedFocused != isWellFocused else { return }
        appliedLit = isWellLit
        appliedFocused = isWellFocused
        guard let layer else { return }
        var fill = NSColor.clear.cgColor
        var stroke = NSColor.clear.cgColor
        if isWellLit {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                fill = NSColor(Theme.Colors.cardFill).cgColor
                stroke = (isWellFocused ? NSColor.controlAccentColor : NSColor(Theme.Colors.cardStroke)).cgColor
            }
        }
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(Theme.Duration.hover)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        layer.backgroundColor = fill
        layer.borderColor = stroke
        CATransaction.commit()
    }

    static func makeClearButton(target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(frame: .zero)
        button.isBordered = false
        button.bezelStyle = .inline
        button.imagePosition = .imageOnly
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        button.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        button.contentTintColor = .tertiaryLabelColor
        button.target = target
        button.action = action
        return button
    }

    /// Matches SwiftUI `Text` compositing; Core Text gamma-lifts semi-transparent `textColor`.
    static func applyTextColor(_ color: Color, to label: NSTextField, in appearance: NSAppearance) {
        var resolved: NSColor = .labelColor
        appearance.performAsCurrentDrawingAppearance {
            resolved = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)
        }
        label.textColor = resolved.withAlphaComponent(1)
        label.alphaValue = resolved.alphaComponent
    }

    private func installTrackingArea() {
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }
}

/// Idle alias displays a plain label; the `NSTextView` mounts only while the cell is being edited.
private final class AliasWellView: SettingsWellView, NSTextViewDelegate {
    var onCommit: ((String, String) -> Void)?
    var onTab: ((Bool) -> Bool)?

    private let placeholderLabel = NSTextField(labelWithString: "Add Alias")
    private let valueLabel = NSTextField(labelWithString: "")
    private lazy var clearButton = Self.makeClearButton(target: self, action: #selector(clearClicked))
    private var editor: NSTextView?

    private var key = ""
    private var storedAlias = ""
    private var isEnabled = true
    private var isEditing = false
    private var cancelledEdit = false
    private var appliedColorState: (enabled: Bool, bright: Bool)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        placeholderLabel.font = .preferredFont(forTextStyle: .caption1)
        placeholderLabel.lineBreakMode = .byTruncatingTail
        placeholderLabel.usesSingleLineMode = true
        placeholderLabel.setAccessibilityElement(false)
        addSubview(placeholderLabel)

        valueLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        valueLabel.lineBreakMode = .byTruncatingTail
        valueLabel.usesSingleLineMode = true
        addSubview(valueLabel)

        addSubview(clearButton)
        setAccessibilityElement(true)
        setAccessibilityRole(.textField)
    }

    override func layout() {
        super.layout()
        let inset = Self.horizontalInset
        let clearW = Self.clearButtonSize
        let hasText = !currentText.isEmpty
        clearButton.frame = NSRect(
            x: bounds.width - inset - clearW, y: ((bounds.height - clearW) / 2).rounded(),
            width: clearW, height: clearW)
        let textW = max(
            0, bounds.width - inset * 2 - (hasText ? clearW + Theme.Spacing.xs : 0))
        // `NSTextField` adds 2pt internal horizontal padding; align ink with `NSTextView`.
        let fieldPad: CGFloat = 2
        let placeholderH = ceil(placeholderLabel.fittingSize.height)
        placeholderLabel.frame = NSRect(
            x: inset - fieldPad, y: ((bounds.height - placeholderH) / 2).rounded(),
            width: textW + fieldPad * 2, height: placeholderH)
        let valueH = ceil(valueLabel.fittingSize.height)
        valueLabel.frame = NSRect(
            x: inset - fieldPad, y: ((bounds.height - valueH) / 2).rounded(),
            width: textW + fieldPad * 2, height: valueH)
        editor?.frame = NSRect(x: inset, y: 0, width: textW, height: bounds.height)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        guard isEnabled else { return }
        let clearW = clearButton.isHidden ? 0 : Self.clearButtonSize + Self.horizontalInset
        let rect = NSRect(x: 0, y: 0, width: max(0, bounds.width - clearW), height: bounds.height)
        addCursorRect(rect, cursor: .iBeam)
    }

    override var acceptsFirstResponder: Bool { isEnabled && !isHidden }

    override var canBecomeKeyView: Bool { isEnabled && !isHidden }

    override func becomeFirstResponder() -> Bool {
        guard isEnabled else { return false }
        if !isEditing {
            // Defer so we don't re-enter `makeFirstResponder` mid-handoff.
            Task { @MainActor [weak self] in
                guard let self, self.window?.firstResponder === self else { return }
                _ = self.beginEditing(selectAll: true)
            }
        }
        return true
    }

    override func accessibilityValue() -> Any? { currentText }

    override func accessibilityPerformPress() -> Bool {
        beginEditing(selectAll: true)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !clearButton.isHidden, clearButton.frame.contains(point) { return }
        if !isEditing { _ = beginEditing(selectAll: false, clickInWindow: event.locationInWindow) }
    }

    override func hoverDidChange() {
        updateVisuals(animated: true)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        appliedColorState = nil
        updateTextColors()
    }

    func configure(key: String, name: String, alias: String, isEnabled: Bool) {
        let keyChanged = self.key != key
        if keyChanged, isEditing { endEditingAndCommitIfNeeded() }
        self.key = key
        self.isEnabled = isEnabled
        if !isEditing { storedAlias = alias }
        if !isEnabled, isEditing { endEditingAndCommitIfNeeded() }
        if keyChanged {
            setAccessibilityLabel("Alias for \(name)")
            clearButton.setAccessibilityLabel("Clear alias for \(name)")
            isHovered = false
        }
        if clearButton.isEnabled != isEnabled { clearButton.isEnabled = isEnabled }
        updateVisuals(animated: false)
    }

    @discardableResult
    func beginEditing(selectAll: Bool, clickInWindow: NSPoint? = nil) -> Bool {
        guard isEnabled, let window else { return false }
        if isEditing, let editor {
            window.makeFirstResponder(editor)
            if selectAll { editor.selectAll(nil) }
            return true
        }
        let field = makeEditor(text: storedAlias)
        editor = field
        isEditing = true
        cancelledEdit = false
        addSubview(field, positioned: .below, relativeTo: clearButton)
        needsLayout = true
        layoutSubtreeIfNeeded()
        updateVisuals(animated: false)
        let focused = window.makeFirstResponder(field)
        if focused {
            if selectAll {
                field.selectAll(nil)
            } else if let clickInWindow, !field.string.isEmpty {
                let index = field.characterIndexForInsertion(at: field.convert(clickInWindow, from: nil))
                field.setSelectedRange(NSRange(location: index, length: 0))
            } else {
                let end = (field.string as NSString).length
                field.setSelectedRange(NSRange(location: end, length: 0))
            }
        }
        return focused
    }

    func endEditingAndCommitIfNeeded() {
        guard isEditing, let editor else { return }
        let draft = editor.string
        let editedKey = key
        isEditing = false
        editor.delegate = nil
        if window?.firstResponder === editor { window?.makeFirstResponder(nil) }
        editor.removeFromSuperview()
        self.editor = nil
        if !cancelledEdit {
            storedAlias = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : draft
            onCommit?(editedKey, draft)
        }
        cancelledEdit = false
        updateVisuals(animated: false)
    }

    func textDidChange(_ notification: Notification) {
        updateVisuals(animated: false)
        needsLayout = true
    }

    func textDidEndEditing(_ notification: Notification) {
        endEditingAndCommitIfNeeded()
    }

    func textView(
        _ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?
    ) -> Bool {
        guard let replacementString, replacementString.contains(where: \.isNewline) else { return true }
        textView.insertText(
            String(replacementString.map { $0.isNewline ? " " : $0 }), replacementRange: range)
        return false
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            window?.makeFirstResponder(nil)
            return true
        case #selector(NSResponder.insertTab(_:)):
            endEditingAndCommitIfNeeded()
            if onTab?(false) != true {
                window?.recalculateKeyViewLoop()
                window?.selectNextKeyView(self)
            }
            return true
        case #selector(NSResponder.insertBacktab(_:)):
            endEditingAndCommitIfNeeded()
            if onTab?(true) != true {
                window?.recalculateKeyViewLoop()
                window?.selectPreviousKeyView(self)
            }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancelledEdit = true
            window?.makeFirstResponder(nil)
            return true
        default:
            return false
        }
    }

    private var currentText: String {
        isEditing ? (editor?.string ?? storedAlias) : storedAlias
    }

    private func makeEditor(text: String) -> NSTextView {
        let field = NSTextView()
        field.delegate = self
        // Matches `FocusReleaseOnOutsideClick`, which checks `isFieldEditor` before resigning.
        field.isFieldEditor = true
        field.isRichText = false
        field.importsGraphics = false
        field.allowsUndo = true
        field.drawsBackground = false
        field.backgroundColor = .clear
        field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.textColor = .labelColor
        field.insertionPointColor = .labelColor
        field.textContainerInset = NSSize(width: 0, height: 5.5)
        field.textContainer?.lineFragmentPadding = 0
        field.textContainer?.maximumNumberOfLines = 1
        field.textContainer?.lineBreakMode = .byTruncatingTail
        field.string = text
        return field
    }

    private func updateVisuals(animated: Bool) {
        let text = currentText
        let isEmpty = text.isEmpty
        if placeholderLabel.isHidden == isEmpty { placeholderLabel.isHidden = !isEmpty }
        let hideValue = isEditing || isEmpty
        if valueLabel.isHidden != hideValue { valueLabel.isHidden = hideValue }
        if !hideValue, valueLabel.stringValue != text { valueLabel.stringValue = text }
        if clearButton.isHidden != isEmpty {
            clearButton.isHidden = isEmpty
            needsLayout = true
            if window != nil { window?.invalidateCursorRects(for: self) }
        }
        isWellFocused = isEditing
        isWellLit = isHovered || isEditing || !isEmpty
        updateTextColors()
        applyWellAppearance(animated: animated)
    }

    private func updateTextColors() {
        let state = (enabled: isEnabled, bright: isHovered || isEditing)
        guard appliedColorState?.enabled != state.enabled
            || appliedColorState?.bright != state.bright
        else { return }
        appliedColorState = state
        if state.enabled {
            let color = state.bright ? Theme.Colors.textSecondary : Theme.Colors.textTertiary
            Self.applyTextColor(color, to: placeholderLabel, in: effectiveAppearance)
            valueLabel.textColor = .labelColor
        } else {
            placeholderLabel.textColor = .disabledControlTextColor
            placeholderLabel.alphaValue = 1
            valueLabel.textColor = .disabledControlTextColor
        }
    }

    @objc private func clearClicked() {
        guard isEnabled else { return }
        if isEditing {
            cancelledEdit = true
            endEditingAndCommitIfNeeded()
        }
        storedAlias = ""
        onCommit?(key, "")
        updateVisuals(animated: false)
    }
}

/// Native shortcut well: unbound prompt, keycap chips, warning icon, and hover clear button.
private final class ShortcutWellView: SettingsWellView {
    var onToggleRecord: ((HotKeyAction) -> Bool)?
    var onClear: ((HotKeyAction) -> Void)?

    private let promptLabel = NSTextField(labelWithString: "Record Hotkey")
    private let warningButton = PassiveHitButton(frame: .zero)
    private lazy var clearButton = Self.makeClearButton(target: self, action: #selector(clearClicked))
    private var chipViews: [KeyCapChipView] = []

    private var action: HotKeyAction?
    private var binding: HotKeyBinding?
    private var isRecording = false
    private var failure: String?
    private var isEnabled = true
    private weak var hotKeys: HotKeyManager?
    private var pressedInside = false
    private var appliedPromptState: (enabled: Bool, bright: Bool)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        promptLabel.font = .preferredFont(forTextStyle: .caption1)
        promptLabel.lineBreakMode = .byTruncatingTail
        promptLabel.usesSingleLineMode = true
        addSubview(promptLabel)

        warningButton.isBordered = false
        warningButton.bezelStyle = .inline
        warningButton.imagePosition = .imageOnly
        warningButton.image = NSImage(
            systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        warningButton.contentTintColor = .systemOrange
        warningButton.target = self
        warningButton.action = #selector(warningClicked)
        warningButton.isHidden = true
        addSubview(warningButton)

        clearButton.isHidden = true
        addSubview(clearButton)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    override func layout() {
        super.layout()
        let inset = Self.horizontalInset
        let clearW = Self.clearButtonSize
        clearButton.frame = NSRect(
            x: bounds.width - inset - clearW, y: ((bounds.height - clearW) / 2).rounded(),
            width: clearW, height: clearW)

        let fieldPad: CGFloat = 2
        let promptH = ceil(promptLabel.fittingSize.height)
        promptLabel.frame = NSRect(
            x: inset - fieldPad, y: ((bounds.height - promptH) / 2).rounded(),
            width: max(0, bounds.width - inset * 2 + fieldPad * 2), height: promptH)

        guard binding != nil else { return }
        let warnW: CGFloat = warningButton.isHidden ? 0 : 14
        let capSizes = chipViews.filter { !$0.isHidden }.map(\.fittingSize)
        let capsWidth = capSizes.reduce(0) { $0 + $1.width }
            + Theme.Spacing.xs * CGFloat(max(0, capSizes.count - 1))
        let totalW = (warnW > 0 ? warnW + Theme.Spacing.xs : 0) + capsWidth
        var x = max(inset, ((bounds.width - totalW) / 2).rounded())
        if !warningButton.isHidden {
            warningButton.frame = NSRect(
                x: x, y: ((bounds.height - 14) / 2).rounded(), width: 14, height: 14)
            x += 14 + Theme.Spacing.xs
        }
        for (chip, size) in zip(chipViews.filter { !$0.isHidden }, capSizes) {
            chip.frame = NSRect(
                x: x, y: ((bounds.height - size.height) / 2).rounded(),
                width: size.width, height: size.height)
            x += size.width + Theme.Spacing.xs
        }
    }

    // Deliberately not focusable (see docs/features/hotkeys.md#recorder); AX press still activates.
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled, let action else { return false }
        return onToggleRecord?(action) ?? false
    }

    override func resetHover() {
        pressedInside = false
        super.resetHover()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, action != nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !clearButton.isHidden, clearButton.frame.contains(point) { return }
        if warningOpensSettings, !warningButton.isHidden, warningButton.frame.contains(point) { return }
        pressedInside = true
    }

    override func mouseUp(with event: NSEvent) {
        guard pressedInside else { return }
        pressedInside = false
        let point = convert(event.locationInWindow, from: nil)
        guard isEnabled, let action, bounds.contains(point) else { return }
        _ = onToggleRecord?(action)
    }

    override func hoverDidChange() {
        updateVisuals(animated: true)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        appliedPromptState = nil
        updatePromptColor()
    }

    func configure(
        action: HotKeyAction?, binding: HotKeyBinding?, isRecording: Bool, failure: String?,
        isEnabled: Bool, hotKeys: HotKeyManager
    ) {
        let actionChanged = self.action != action
        let wasRecording = self.isRecording
        if actionChanged, let oldAction = self.action, hotKeys.recordingAction == oldAction {
            hotKeys.recordingAction = nil
        }
        if actionChanged, wasRecording { clearActiveRecorder() }
        self.action = action
        self.hotKeys = hotKeys
        self.isEnabled = isEnabled
        self.isRecording = isRecording
        if actionChanged || !isEnabled { pressedInside = false }
        if actionChanged { isHovered = false }

        let hideAll = action == nil
        if isHidden != hideAll { isHidden = hideAll }
        guard action != nil else {
            self.binding = nil
            self.failure = nil
            rebuildChips(for: nil)
            updateWarning()
            clearButton.isHidden = true
            isWellLit = false
            applyWellAppearance(animated: false)
            return
        }

        if isRecording {
            hotKeys.capture.setActiveRecorderView(self)
        } else if wasRecording {
            hotKeys.capture.clearActiveRecorderView(self)
        }

        let bindingChanged = self.binding != binding
        let failureChanged = self.failure != failure
        self.binding = binding
        self.failure = failure
        if bindingChanged { rebuildChips(for: binding) }
        for chip in chipViews where !chip.isHidden { chip.setEnabled(isEnabled) }
        if failureChanged || bindingChanged { updateWarning() }

        updateVisuals(animated: false)
        if bindingChanged || wasRecording != isRecording || actionChanged {
            setAccessibilityLabel(
                binding.map { $0.keycaps.joined(separator: " ") }
                    ?? (isRecording ? "Listening…" : "Record Hotkey"))
        }
    }

    func clearActiveRecorder() {
        hotKeys?.capture.clearActiveRecorderView(self)
    }

    private var warningOpensSettings: Bool {
        guard let binding else { return false }
        return binding.usesModifierTapMonitor || binding.overridesSystemShortcut
    }

    private func rebuildChips(for binding: HotKeyBinding?) {
        guard let binding else {
            for chip in chipViews where !chip.isHidden { chip.isHidden = true }
            return
        }
        let caps = binding.recorderKeycaps
        let prefix = binding.recorderPrefix
        while chipViews.count < caps.count {
            let chip = KeyCapChipView(frame: .zero)
            addSubview(chip, positioned: .below, relativeTo: clearButton)
            chipViews.append(chip)
        }
        for (index, chip) in chipViews.enumerated() {
            if index < caps.count {
                chip.isHidden = false
                chip.configure(text: caps[index], prefix: prefix, isEnabled: isEnabled)
            } else {
                chip.isHidden = true
            }
        }
        needsLayout = true
    }

    private func updateWarning() {
        guard let binding, let failure else {
            if !warningButton.isHidden {
                warningButton.isHidden = true
                needsLayout = true
            }
            return
        }
        warningButton.isHidden = false
        warningButton.isEnabled = isEnabled
        warningButton.passesClicksThrough = !warningOpensSettings
        if binding.usesModifierTapMonitor {
            warningButton.setAccessibilityLabel("Open Input Monitoring settings")
            warningButton.toolTip = failure
        } else if binding.overridesSystemShortcut {
            warningButton.setAccessibilityLabel("Open Accessibility settings")
            warningButton.toolTip = failure
        } else {
            warningButton.setAccessibilityLabel(failure)
            warningButton.toolTip = "\(failure). Click the shortcut to record another or retry."
        }
        needsLayout = true
    }

    private func updateVisuals(animated: Bool) {
        let hasBinding = binding != nil
        if promptLabel.isHidden != hasBinding { promptLabel.isHidden = hasBinding }
        if !hasBinding {
            let text = isRecording ? "Listening…" : "Record Hotkey"
            if promptLabel.stringValue != text { promptLabel.stringValue = text }
        }
        let hideClear = !(hasBinding && isHovered && isEnabled)
        if clearButton.isHidden != hideClear { clearButton.isHidden = hideClear }
        isWellLit = isRecording || isHovered || hasBinding
        updatePromptColor()
        applyWellAppearance(animated: animated)
    }

    private func updatePromptColor() {
        let state = (enabled: isEnabled, bright: isRecording || isHovered)
        guard appliedPromptState?.enabled != state.enabled
            || appliedPromptState?.bright != state.bright
        else { return }
        appliedPromptState = state
        if state.enabled {
            let color = state.bright ? Theme.Colors.textSecondary : Theme.Colors.textTertiary
            Self.applyTextColor(color, to: promptLabel, in: effectiveAppearance)
        } else {
            promptLabel.textColor = .disabledControlTextColor
            promptLabel.alphaValue = 1
        }
    }

    @objc private func clearClicked() {
        guard isEnabled, let action else { return }
        onClear?(action)
    }

    @objc private func warningClicked() {
        guard let binding, isEnabled else { return }
        if binding.usesModifierTapMonitor {
            Permissions.openInputMonitoringSettings()
        } else if binding.overridesSystemShortcut {
            Permissions.openAccessibilitySettings()
        }
    }
}

/// Warning glyph that keeps its orange tint even when non-clickable, passing clicks to the well.
private final class PassiveHitButton: NSButton {
    var passesClicksThrough = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        passesClicksThrough ? nil : super.hitTest(point)
    }
}

/// One recorder keycap chip matching `ShortcutRecorder.boundLabel`.
private final class KeyCapChipView: NSView {
    private let label = NSTextField(labelWithString: "")
    private var cachedSize = NSSize(width: Theme.Size.recorderKeyCap, height: Theme.Size.recorderKeyCap)
    private var currentText = ""
    private var currentPrefix: String?
    private var isEnabled = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Theme.Radius.recorderKeyCap
        layer?.cornerCurve = .continuous
        label.alignment = .center
        label.lineBreakMode = .byClipping
        label.usesSingleLineMode = true
        addSubview(label)
        applyColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override var fittingSize: NSSize { cachedSize }

    override func layout() {
        super.layout()
        let size = label.fittingSize
        label.frame = NSRect(
            x: ((bounds.width - size.width) / 2).rounded(),
            y: ((bounds.height - size.height) / 2).rounded(),
            width: ceil(size.width), height: ceil(size.height))
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    /// Exact glyph size without AppKit's 2pt horizontal text-field padding, so 5-cap chords fit.
    private static func textSize(_ text: String, prefix: String?, font: NSFont) -> NSSize {
        if let prefix {
            let prefixFont = NSFont.systemFont(ofSize: font.pointSize * 0.8)
            let pSize = (prefix as NSString).size(withAttributes: [.font: prefixFont])
            let tSize = (text as NSString).size(withAttributes: [.font: font])
            return NSSize(
                width: pSize.width + Theme.Spacing.xxs + tSize.width,
                height: max(pSize.height, tSize.height))
        }
        return (text as NSString).size(withAttributes: [.font: font])
    }

    func configure(text: String, prefix: String?, isEnabled: Bool) {
        let changed = text != currentText || prefix != currentPrefix || isEnabled != self.isEnabled
        guard changed else { return }
        currentText = text
        currentPrefix = prefix
        self.isEnabled = isEnabled
        updateAttributedLabel()
        let font = NSFont.preferredFont(forTextStyle: .caption1)
        let glyphSize = Self.textSize(text, prefix: prefix, font: font)
        cachedSize = NSSize(
            width: max(Theme.Size.recorderKeyCap, ceil(glyphSize.width) + Theme.Spacing.xs * 2),
            height: max(Theme.Size.recorderKeyCap, ceil(glyphSize.height)))
        needsLayout = true
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        updateAttributedLabel()
    }

    private func updateAttributedLabel() {
        let font = NSFont.preferredFont(forTextStyle: .caption1)
        let color: NSColor = isEnabled ? .secondaryLabelColor : .disabledControlTextColor
        if let prefix = currentPrefix {
            let prefixFont = NSFont.systemFont(ofSize: font.pointSize * 0.8)
            let result = NSMutableAttributedString(
                string: prefix,
                attributes: [.font: prefixFont, .foregroundColor: color, .kern: Theme.Spacing.xxs])
            result.append(NSAttributedString(
                string: currentText, attributes: [.font: font, .foregroundColor: color]))
            label.attributedStringValue = result
        } else {
            label.font = font
            label.textColor = color
            label.stringValue = currentText
        }
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        }
    }
}
