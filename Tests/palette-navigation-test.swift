import CoreGraphics
import Foundation

/// Going back has to look like never having left: same screen, same query, same row.
@main
@MainActor
struct PaletteNavigationTests {
    static var failures = 0
    static var passes = 0

    static func expect(_ condition: Bool, _ message: String) {
        if condition {
            passes += 1
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    /// A launcher with a search typed into it, which is what a back step has to bring back.
    static func searchingLauncher() -> PaletteState {
        let vm = PaletteState()
        vm.prepare(mode: .launcher)
        vm.query = "clipboard"
        vm.selection = 3
        return vm
    }

    static func main() {
        let clipboard = PaletteState()
        clipboard.prepare(mode: .clipboard)
        clipboard.editedSelection = 3
        clipboard.deliver(.quickLook)
        let delivery = clipboard.delivery
        clipboard.deliver(.quickLook)
        expect(clipboard.delivery != delivery, "the same chord pressed twice is delivered twice")
        expect(clipboard.editedSelection == 3, "a preview preserves the edited entry")
        clipboard.query = "new search"
        expect(clipboard.editedSelection == nil, "a new query chooses its own landing row")
        clipboard.editedSelection = 1
        clipboard.clipboardFilter = .image
        expect(clipboard.editedSelection == nil, "a filter change chooses a new landing row")

        openingDisarmed()
        deliberateMovementArms()
        scrollingDisarms()
        driftDoesNotRearm()
        theDisarmTokenClearsLitRows()
        focusGuardBehavior()

        let vm = searchingLauncher()
        expect(!vm.canGoBack, "a prepared screen is a root with nothing behind it")

        vm.push(mode: .clipboard)
        expect(
            vm.mode == .clipboard && vm.query.isEmpty && vm.selection == 0,
            "a pushed screen opens as fresh as a prepared one")
        expect(vm.canGoBack, "the screen it was pushed over is still there to return to")

        vm.emojiCategoryFilter = .pinned

        expect(vm.pop(), "a pushed screen has a step back")
        expect(
            vm.mode == .launcher && vm.query == "clipboard" && vm.selection == 3,
            "the back step restores the screen, its query and its selection")
        expect(!vm.canGoBack, "the restored screen is the root again")
        expect(!vm.pop(), "a root has nowhere left to go")
        expect(
            vm.mode == .launcher && vm.query == "clipboard",
            "a refused back step leaves the screen untouched")

        let freshEmoji = searchingLauncher()
        freshEmoji.emojiCategoryFilter = .category(.flags)
        freshEmoji.prepare(mode: .emoji)
        expect(
            freshEmoji.emojiCategoryFilter == .all,
            "a fresh emoji screen restores all categories")

        // A list snapped to the top would throw away the very selection being restored.
        let tokens = searchingLauncher()
        tokens.push(mode: .emoji)
        let reset = tokens.resetToken
        let follow = tokens.followToken
        expect(tokens.pop(), "the emoji screen goes back to the launcher")
        expect(tokens.resetToken == reset, "a back step does not snap the restored list to the top")
        expect(tokens.followToken != follow, "it scrolls the restored row into view instead")

        let nested = searchingLauncher()
        nested.push(mode: .calculatorHistory)
        nested.query = "github"
        nested.push(mode: .dictionary)
        expect(
            nested.pop() && nested.mode == .calculatorHistory && nested.query == "github",
            "a pushed screen returns to the calculator history search it was opened over")
        expect(
            nested.pop() && nested.mode == .launcher && nested.query == "clipboard",
            "and calculator history returns to the search that found it")

        // `replace` is for a screen swapping its own contents, which is not a step of its own.
        let replaced = searchingLauncher()
        replaced.push(mode: .calculatorHistory)
        replaced.replace(mode: .calculatorHistory)
        expect(replaced.canGoBack, "swapping a screen's contents keeps what it was opened over")
        expect(
            replaced.pop() && replaced.mode == .launcher,
            "so one back step still lands on the launcher")

        let summoned = searchingLauncher()
        summoned.push(mode: .clipboard)
        summoned.prepare(mode: .emoji)
        expect(!summoned.canGoBack, "a summon is a new root, not a step onto the old stack")

        let ringed = searchingLauncher()
        ringed.push(mode: .clipboard)
        ringed.resetNavigation()
        expect(
            !ringed.canGoBack && ringed.mode == .clipboard,
            "closing the Tab ring drops the stack without disturbing the screen")

        let hopped = searchingLauncher()
        hopped.pushCarryingQuery(mode: .clipboard)
        expect(
            hopped.mode == .clipboard && hopped.query == "clipboard" && hopped.selection == 3,
            "a ring hop carries the query and the row it was on")
        expect(
            hopped.pop() && hopped.mode == .launcher && hopped.query == "clipboard",
            "and the screen it crossed from is the step back")

        let chatted = searchingLauncher()
        chatted.push(mode: .calculatorHistory)
        chatted.query = "github"
        chatted.push(mode: .clipboard)
        expect(
            chatted.pop() && chatted.mode == .calculatorHistory && chatted.query == "github",
            "leaving a screen keeps its query to come back to")
        expect(
            chatted.pop() && chatted.mode == .launcher,
            "and a second step back reaches the launcher the ring started on")

        let pasted = searchingLauncher()
        pasted.query = "\nfirst pasted row,\r\nsecond pasted row\u{2028}third\n"
        expect(
            pasted.collapseQueryLineBreaks() && pasted.query == "first pasted row, second pasted row third",
            "a multi-line paste collapses to one line with no edge breaks")
        expect(
            !pasted.collapseQueryLineBreaks() && pasted.query == "first pasted row, second pasted row third",
            "a single-line query is left alone")

        print("\(passes) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    static let rest = CGPoint(x: 400, y: 300)

    /// A palette shown with the pointer already resting over a row: disarmed, anchored there.
    static func shown() -> PaletteState {
        let state = PaletteState()
        state.disarmHoverHighlight(pointerAt: rest)
        return state
    }

    /// Moves the pointer far enough to count, which is how every armed case below gets armed.
    static func armed() -> PaletteState {
        let state = shown()
        state.notePointerMoved(to: CGPoint(x: rest.x + 40, y: rest.y))
        return state
    }

    static func openingDisarmed() {
        let state = shown()
        expect(!state.hoverHighlightArmed, "a palette just shown is disarmed")
        state.notePointerMoved(to: rest)
        expect(!state.hoverHighlightArmed, "a mouse-moved event that has not moved arms nothing")
        let state2 = armed()
        state2.prepare(mode: .clipboard)
        expect(!state2.hoverHighlightArmed, "switching mode disarms the highlight again")
    }

    static func deliberateMovementArms() {
        expect(armed().hoverHighlightArmed, "a pointer moved across the panel arms the highlight")

        let diagonal = shown()
        diagonal.notePointerMoved(to: CGPoint(x: rest.x + 3, y: rest.y + 3))
        expect(diagonal.hoverHighlightArmed, "movement is measured as a distance, not per axis")

        let creeping = shown()
        for step in 1...4 {
            creeping.notePointerMoved(to: CGPoint(x: rest.x + CGFloat(step), y: rest.y))
        }
        expect(creeping.hoverHighlightArmed, "and it accumulates: the anchor holds while it moves")
    }

    static func scrollingDisarms() {
        let scrolled = armed()
        scrolled.disarmHoverHighlight(pointerAt: rest)
        expect(!scrolled.hoverHighlightArmed, "a scroll drops the highlight")

        let stillScrolling = armed()
        // Re-anchor each scroll event so pointer drift cannot accumulate into a deliberate move.
        for step in 1...20 {
            stillScrolling.disarmHoverHighlight(
                pointerAt: CGPoint(x: rest.x + CGFloat(step), y: rest.y))
            stillScrolling.notePointerMoved(to: CGPoint(x: rest.x + CGFloat(step), y: rest.y))
        }
        expect(
            !stillScrolling.hoverHighlightArmed,
            "a wheel nudging the mouse a point per click stays disarmed for the whole gesture")
    }

    static func driftDoesNotRearm() {
        let state = armed()
        state.disarmHoverHighlight(pointerAt: rest)
        // The mouse-moved AppKit delivers as the gesture ends carries the pointer it already had.
        state.notePointerMoved(to: rest)
        expect(!state.hoverHighlightArmed, "the gesture's own trailing mouse-moved re-arms nothing")
        state.notePointerMoved(to: CGPoint(x: rest.x + 2, y: rest.y + 1))
        expect(!state.hoverHighlightArmed, "nor does a hand resting on the mouse jogging it a point")
        state.notePointerMoved(to: CGPoint(x: rest.x + 12, y: rest.y))
        expect(state.hoverHighlightArmed, "a real move afterwards brings the highlight back")
    }

    static func theDisarmTokenClearsLitRows() {
        let state = armed()
        let token = state.hoverDisarmToken
        state.disarmHoverHighlight(pointerAt: rest)
        expect(state.hoverDisarmToken != token, "disarming bumps the token that clears lit rows")

        let quiet = state.hoverDisarmToken
        state.disarmHoverHighlight(pointerAt: rest)
        state.notePointerMoved(to: rest)
        expect(
            state.hoverDisarmToken == quiet,
            "an already-disarmed palette bumps nothing, so a scroll re-renders no rows")

        state.notePointerMoved(to: CGPoint(x: rest.x + 40, y: rest.y))
        expect(
            state.hoverDisarmToken == quiet, "and arming is silent: pointer movement never rebuilds")
    }

    static func focusGuardBehavior() {
        var guardState = PaletteFocusGuard()
        let first = guardState.noteShow(at: 10.0, frontmostPID: 42)
        expect(
            guardState.shouldSuppressResignKey(at: 10.01, mouseButtonsDown: false, frontmostPID: 42),
            "transient blur during initial focus check is held")
        expect(
            !guardState.shouldSuppressResignKey(at: 10.01, mouseButtonsDown: true, frontmostPID: 42),
            "a click-away mouse press is never suppressed")
        expect(
            !guardState.shouldSuppressResignKey(
                at: 10.01, mouseButtonsDown: false, frontmostPID: 99),
            "switching to another app is never suppressed")
        expect(
            guardState.evaluateFocusCheck(
                generation: first, isVisible: true, isKey: false, frontmostPID: 42, at: 10.01) == .retryFocus,
            "missed initial key focus retries once")
        expect(
            guardState.evaluateFocusCheck(
                generation: first, isVisible: true, isKey: false, frontmostPID: 42, at: 10.18) == .hideDeferred,
            "a failed retry dismisses at grace end")
        let settled = guardState.noteShow(at: 10.0, frontmostPID: 42)
        guardState.noteBecameKey()
        expect(
            guardState.evaluateFocusCheck(
                generation: settled, isVisible: true, isKey: true, frontmostPID: 42, at: 10.01) == .none,
            "the initial check passes while key")
        expect(
            guardState.shouldSuppressResignKey(
                at: 10.10, mouseButtonsDown: false, frontmostPID: 42),
            "blur inside the 180 ms grace window is suppressed")
        let remaining = guardState.graceRemaining(at: 10.10)
        expect(remaining.map { abs($0 - 0.08) < 0.0001 } == true, "a late blur waits only the remaining grace")
        expect(
            guardState.evaluateFocusCheck(
                generation: settled, isVisible: true, isKey: false, frontmostPID: 42, at: 10.11) == .none,
            "an early check cannot drain a held blur")
        expect(
            guardState.evaluateFocusCheck(
                generation: settled, isVisible: true, isKey: false, frontmostPID: 42, at: 10.18) == .hideDeferred,
            "a blur after the initial check drains at grace end")
        expect(
            !guardState.shouldSuppressResignKey(
                at: 10.25, mouseButtonsDown: false, frontmostPID: 42),
            "blur after the grace window dismisses normally")
        let recovered = guardState.noteShow(at: 10.5, frontmostPID: 42)
        _ = guardState.evaluateFocusCheck(
            generation: recovered, isVisible: true, isKey: false, frontmostPID: 42, at: 10.51)
        guardState.noteBecameKey()
        expect(guardState.graceRemaining(at: 10.52) == nil, "key return cancels retry verification")
        let missed = guardState.noteShow(at: 11, frontmostPID: 42)
        expect(
            guardState.evaluateFocusCheck(
                generation: missed, isVisible: true, isKey: false, frontmostPID: 99, at: 11.01) == .hideDeferred,
            "an app switch dismisses even if the palette never became key")
        let hidden = guardState.noteHide()
        expect(hidden != first, "hiding advances the show generation")
        expect(
            guardState.evaluateFocusCheck(
                generation: first, isVisible: true, isKey: false, frontmostPID: 42, at: 12) == .none,
            "stale focus checks from an earlier summon are ignored")
    }
}
