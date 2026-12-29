import Foundation

/// Every row chord resolves to exactly the shortcut the old per-chord handlers answered.
@main
@MainActor
struct PaletteShortcutTests {
    static var failures = 0
    static var passes = 0

    static func expect(_ actual: PaletteShortcut?, _ expected: PaletteShortcut?, _ message: String) {
        if actual == expected {
            passes += 1
        } else {
            failures += 1
            let got = String(describing: actual)
            print("FAIL: \(message) — got \(got), want \(String(describing: expected))")
        }
    }

    static func expect(
        _ actual: PaletteShortcut.Navigation?, _ expected: PaletteShortcut.Navigation?,
        _ message: String
    ) {
        if actual == expected {
            passes += 1
        } else {
            failures += 1
            let got = String(describing: actual)
            print("FAIL: \(message) — got \(got), want \(String(describing: expected))")
        }
    }

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func resolve(
        _ key: Character?, command: Bool = false, shift: Bool = false, option: Bool = false,
        control: Bool = false, delete: Bool = false
    ) -> PaletteShortcut? {
        PaletteShortcut.resolve(
            command: command, shift: shift, option: option, control: control, isDeleteKey: delete,
            matches: { $0 == key })
    }

    static func main() {
        expect(resolve(nil, command: true, delete: true), .commandDelete, "⌘⌫ deletes the row")
        expect(resolve(nil, delete: true), nil, "a bare backspace stays with the field")
        expect(resolve(nil, control: true, delete: true), nil, "⌃⌫ is no row chord")

        expect(resolve("c", command: true), nil, "bare ⌘C stays with the search field")
        expect(
            resolve("c", command: true, shift: true, option: true, control: true), nil,
            "no second modifier makes ⌘C a row chord")

        expect(resolve("e", command: true), .editEntry, "⌘E edits the selected text")
        expect(resolve("y", command: true), .quickLook, "⌘Y previews the item")
        expect(resolve("e", command: true, shift: true), nil, "a modified shortcut never edits")
        expect(resolve("y", command: true, option: true), nil, "a modified shortcut never previews")
        expect(resolve("v", command: true), nil, "bare ⌘V stays with the search field")
        expect(resolve("t", command: true, shift: true), .copyText, "⇧⌘T copies an image's text")
        expect(resolve("t", command: true), nil, "bare ⌘T stays with the search field")
        expect(
            resolve("t", command: true, shift: true, option: true), .copyText,
            "an extra Option still reads ⇧⌘T")

        expect(resolve("x", control: true), .delete, "⌃X deletes the row")
        expect(resolve("x", shift: true, control: true), .deleteAll, "⌃⇧X deletes everything")
        expect(resolve("x", command: true, control: true), .delete, "an extra ⌘ still reads ⌃X")
        expect(resolve("x", command: true), nil, "⌘X stays with the search field")

        expect(resolve("h", command: true, shift: true), .hideFromSearch, "⇧⌘H hides the row")
        expect(resolve("h", command: true), nil, "⌘H is not the hide chord")
        expect(resolve("q", shift: true, control: true), .quit, "⌃⇧Q quits the app")
        expect(resolve("q", control: true), nil, "⌃Q is not the quit chord")
        expect(
            resolve("q", shift: true, option: true, control: true), .forceQuit,
            "⌃⌥⇧Q force quits the app")
        expect(resolve("r", command: true), .restart, "⌘R restarts the app")
        expect(resolve("r", command: true, shift: true), .restart, "an extra Shift still reads ⌘R")

        expect(resolve(",", command: true), nil, "⌘, stays the app's own Settings")

        expect(resolve("k", command: true), nil, "⌘K belongs to the Actions menu")
        expect(resolve("p", command: true), nil, "⌘P belongs to the header filter")
        expect(resolve("a"), nil, "typing is never a chord")

        let expanded: [PaletteShortcut] = [.copyText, .editEntry, .quickLook, .hideFromSearch, .quit, .forceQuit, .restart]
        let anywhere: [PaletteShortcut] = [
            .commandDelete, .delete, .deleteAll, .pin, .pinSlot(0), .copyCalculation
        ]
        for shortcut in expanded {
            expect(shortcut.requiresExpanded, "\(shortcut) is skipped in the compact bar")
        }
        for shortcut in anywhere {
            expect(!shortcut.requiresExpanded, "\(shortcut) also acts in the compact bar")
        }

        let closing: [PaletteShortcut] = [
            .delete, .deleteAll, .copyText, .copyCalculation, .hideFromSearch, .editEntry, .quickLook
        ]
        let leaving: [PaletteShortcut] = [
            .commandDelete, .quit, .forceQuit, .restart, .pin, .pinSlot(0)
        ]
        for shortcut in closing {
            expect(shortcut.closesMenu, "\(shortcut) closes an open menu")
        }
        for shortcut in leaving {
            expect(!shortcut.closesMenu, "\(shortcut) leaves an open menu as it is")
        }

        expectNavigation()

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static func expectNavigation() {
        typealias Nav = PaletteShortcut.Navigation

        expect(Nav.resolve(key: .up), .step(-1), "bare ↑ steps up")
        expect(Nav.resolve(key: .down), .step(1), "bare ↓ steps down")

        expect(Nav.resolve(key: .up, command: true), .first, "⌘↑ jumps to first row")
        expect(Nav.resolve(key: .down, command: true), .last, "⌘↓ jumps to last row")
        expect(Nav.resolve(key: .home), .first, "Home jumps to first row")
        expect(Nav.resolve(key: .end), .last, "End jumps to last row")

        expect(Nav.resolve(key: .up, option: true), .page(-1), "⌥↑ jumps up a page")
        expect(Nav.resolve(key: .down, option: true), .page(1), "⌥↓ jumps down a page")
        expect(Nav.resolve(key: .pageUp), .page(-1), "Page Up jumps up a page")
        expect(Nav.resolve(key: .pageDown), .page(1), "Page Down jumps down a page")

        expect(
            Nav.resolve(key: .up, command: true, option: true), .reorderPin(-1),
            "⌥⌘↑ stays reserved for pin reordering")
        expect(
            Nav.resolve(key: .down, command: true, option: true), .reorderPin(1),
            "⌥⌘↓ stays reserved for pin reordering")

        expect(Nav.resolve(key: .up, shift: true), nil, "⇧↑ stays with text selection")
        expect(Nav.resolve(key: .down, command: true, shift: true), nil, "⇧⌘↓ stays with selection")
        expect(Nav.resolve(key: .up, shift: true, option: true), nil, "⇧⌥↑ stays with selection")
        expect(
            Nav.resolve(key: .up, command: true, shift: true, option: true), nil,
            "⇧⌥⌘↑ is not pin reordering")
        expect(Nav.resolve(key: .up, control: true), nil, "⌃↑ stays with the system")
        expect(Nav.resolve(key: .down, command: true, control: true), nil, "⌃⌘↓ is ignored")

        expect(Nav.resolve(key: .home, command: true), nil, "modified Home is ignored")
        expect(Nav.resolve(key: .end, option: true), nil, "modified End is ignored")
        expect(Nav.resolve(key: .pageUp, shift: true), nil, "modified Page Up is ignored")
        expect(Nav.resolve(key: .pageDown, control: true), nil, "modified Page Down is ignored")

        expect(Nav.resolveControl("n", control: true), .step(1), "⌃N steps down")
        expect(Nav.resolveControl("p", control: true), .step(-1), "⌃P steps up")
        expect(Nav.resolveControl("j", control: true), .step(1), "⌃J steps down")
        expect(Nav.resolveControl("k", control: true), .step(-1), "⌃K steps up")
        expect(Nav.resolveControl("J", control: true), .step(1), "case-insensitive ⌃J steps down")
        expect(Nav.resolveControl("K", control: true), .step(-1), "case-insensitive ⌃K steps up")
        expect(Nav.resolveControl("k", command: true), nil, "⌘K never collides with ⌃K")
        expect(
            Nav.resolveControl("k", command: true, control: true), nil,
            "⌃⌘K does not step selection")
        expect(
            Nav.resolveControl("j", shift: true, control: true), nil,
            "⌃⇧J does not step selection")
        expect(
            Nav.resolveControl("k", option: true, control: true), nil,
            "⌃⌥K does not step selection")
        expect(Nav.resolveControl("j"), nil, "plain j is never navigation")
        expect(Nav.resolveControl("f", control: true), nil, "⌃F stays horizontal")
        expect(Nav.resolveControl("b", control: true), nil, "⌃B stays horizontal")
        expect(Nav.resolveControl("x", control: true), nil, "⌃X stays delete")
    }
}
