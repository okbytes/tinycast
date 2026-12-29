import AppKit

/// Owns copying a calculation out: the inline card records history, a history row never re-records.
@MainActor
@Observable
final class CalculatorCoordinator {
    @ObservationIgnored private let calcHistory: CalculatorHistoryStore
    @ObservationIgnored private let paletteCoordinator: PaletteCoordinator
    @ObservationIgnored private unowned let core: AppCore
    /// Last accepted numeric, unit, or currency answer, resolved by `ans` and `_`.
    private(set) var lastAnswer: CalcValue?

    init(
        calcHistory: CalculatorHistoryStore, paletteCoordinator: PaletteCoordinator, core: AppCore
    ) {
        self.calcHistory = calcHistory
        self.paletteCoordinator = paletteCoordinator
        self.core = core
    }

    /// Both the ⌃⇧X chord and the menu row land here, so neither can skip the confirmation.
    func deleteAllHistory() async {
        guard
            await core.confirm(
                title: "Clear calculation history?",
                message: "Every past calculation goes. This can't be undone.",
                symbol: PaletteMode.calculatorHistory.systemImage, confirmTitle: "Clear History")
        else { return }
        calcHistory.clearAll()
        lastAnswer = nil
    }

    /// History records the canonical answer; only what reaches the pasteboard is localized.
    private var format: CalcNumberFormat { core.calcNumberFormat }

    /// Enter on the inline calculator card: copy the answer, remember the calculation, dismiss.
    func copyCalculatorResult(_ result: CalcResult) {
        guard case .value(let display, let copyText) = result.payload else { return }
        if let answer = result.lastAnswer { lastAnswer = answer }
        calcHistory.record(expression: result.expression, result: display)
        paletteCoordinator.hidePalette(restoreFocus: false)
        Paster.copyPlainText(format.localized(copyText))
    }

    /// `⌘↵` on the card: the answer becomes the query, so the next step chains onto it.
    @discardableResult
    func putAnswerInSearchBar(_ result: CalcResult) -> Bool {
        guard case .value(let display, let copyText) = result.payload, result.canChain,
            !core.palette.isComposing
        else { return false }
        if let answer = result.lastAnswer { lastAnswer = answer }
        calcHistory.record(expression: result.expression, result: display)
        core.palette.rewriteQuery(format.localized(copyText))
        return true
    }

    /// `⇧⌘↵` on the card: the whole calculation, for pasting into a note or a message.
    func copyCalculationWithExpression(_ result: CalcResult) {
        guard case .value(let display, let copyText) = result.payload else { return }
        if let answer = result.lastAnswer { lastAnswer = answer }
        calcHistory.record(expression: result.expression, result: display)
        paletteCoordinator.hidePalette(restoreFocus: false)
        let format = format
        Paster.copyPlainText(
            "\(format.localizedExpression(result.expression)) = \(format.localized(copyText))")
    }

    /// Enter on a Calculator History row: re-copy the stored answer (no re-record).
    func copyHistoryEntry(_ entry: CalcHistoryEntry) {
        if let answer = CalcEngine.answerValue(for: entry.copyText) { lastAnswer = answer }
        paletteCoordinator.hidePalette(restoreFocus: false)
        Paster.copyPlainText(format.localized(entry.copyText))
    }

    func copyHistoryExpression(_ entry: CalcHistoryEntry) {
        paletteCoordinator.hidePalette(restoreFocus: false)
        Paster.copyPlainText(format.localizedExpression(entry.expression))
    }
}
