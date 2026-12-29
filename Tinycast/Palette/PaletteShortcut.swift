import Foundation

/// A chord aimed at the selected row. The palette recognises it; the screen decides what it does.
enum PaletteShortcut: Equatable {
    /// ⌘⌫ or ⌘⌦.
    case commandDelete
    /// ⌃X.
    case delete
    /// ⌃⇧X.
    case deleteAll
    /// ⇧⌘T.
    case copyText
    case editEntry, quickLook
    /// ⇧⌘↵, matched by the Return handler rather than `resolve`.
    case copyCalculation
    /// ⇧⌘H.
    case hideFromSearch
    /// ⌃⇧Q.
    case quit
    /// ⌃⌥⇧Q.
    case forceQuit
    /// ⌘R.
    case restart
    /// ⌘., which AppKit binds to `cancelOperation:`, so it arrives as a token instead of a key.
    case pin
    /// ⌘1…⌘0, matched by key code in the panel and handed over as a slot.
    case pinSlot(Int)
    /// ⌘+, ⌘- and ⌘0.
    case zoomIn, zoomOut, actualSize

    /// `matches` compares the pressed key through the active layout, so the letters stay positional.
    static func resolve(
        command: Bool, shift: Bool, option: Bool, control: Bool, isDeleteKey: Bool,
        matches: (Character) -> Bool
    ) -> Self? {
        if isDeleteKey { return command ? .commandDelete : nil }
        if command, !shift, !option, !control {
            if matches("e") { return .editEntry }
            if matches("y") { return .quickLook }
        }
        if command, shift, matches("t") { return .copyText }
        if control, matches("x") { return shift ? .deleteAll : .delete }
        if command, shift, matches("h") { return .hideFromSearch }
        if control, shift, matches("q") { return option ? .forceQuit : .quit }
        if command, matches("r") { return .restart }
        return nil
    }

    /// The compact bar shows no selection, so a chord aimed at a highlighted row waits for the list.
    var requiresExpanded: Bool {
        switch self {
        case .copyText, .editEntry, .quickLook, .hideFromSearch, .quit, .forceQuit, .restart:
            true
        case .commandDelete, .delete, .deleteAll, .pin, .pinSlot, .copyCalculation, .zoomIn, .zoomOut,
            .actualSize:
            false
        }
    }

    var closesMenu: Bool {
        switch self {
        case .delete, .deleteAll, .copyText, .editEntry, .quickLook, .copyCalculation, .hideFromSearch:
            true
        case .commandDelete, .quit, .forceQuit, .restart, .pin, .pinSlot, .zoomIn, .zoomOut, .actualSize:
            false
        }
    }

    /// Vertical list, grid and menu navigation keys resolved independently of AppKit.
    enum NavigationKey: Equatable, Sendable {
        case up
        case down
        case home
        case end
        case pageUp
        case pageDown
    }

    /// Universal vertical navigation action, keeping ⌥⌘↑/↓ separate for pin reordering.
    enum Navigation: Equatable, Sendable {
        case step(Int)
        case page(Int)
        case first
        case last
        case reorderPin(Int)

        static func resolve(
            key: NavigationKey, command: Bool = false, shift: Bool = false,
            option: Bool = false, control: Bool = false
        ) -> Self? {
            guard !shift, !control else { return nil }
            switch key {
            case .up:
                if command, option { return .reorderPin(-1) }
                if command { return .first }
                if option { return .page(-1) }
                return .step(-1)
            case .down:
                if command, option { return .reorderPin(1) }
                if command { return .last }
                if option { return .page(1) }
                return .step(1)
            case .home:
                return !command && !option ? .first : nil
            case .end:
                return !command && !option ? .last : nil
            case .pageUp:
                return !command && !option ? .page(-1) : nil
            case .pageDown:
                return !command && !option ? .page(1) : nil
            }
        }

        /// Control-only letter bindings (`⌃N`/`⌃P`/`⌃J`/`⌃K`) for lists and open menus.
        static func resolveControl(
            _ character: String?, command: Bool = false, shift: Bool = false,
            option: Bool = false, control: Bool = false
        ) -> Self? {
            guard control, !command, !shift, !option else { return nil }
            switch character?.lowercased() {
            case "n", "j": return .step(1)
            case "p", "k": return .step(-1)
            default: return nil
            }
        }
    }
}
