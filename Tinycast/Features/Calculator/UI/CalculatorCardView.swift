import SwiftUI

extension AppCore {
    /// Reads both observables, so a changed setting or region re-renders every calculator surface.
    var calcNumberFormat: CalcNumberFormat { regionNumberFormat.format(for: settings.calcNumberStyle) }
}

/// One-deep memo over `CalcEngine.evaluate`, keyed on rates, format, and `lastAnswer`.
@MainActor
enum CalcMemo {
    private struct Cache {
        let query: String
        let stamp: Date?
        let region: String?
        let format: CalcNumberFormat
        let lastAnswer: CalcValue?
        let result: CalcResult?
    }

    private static var cache: Cache?

    /// The answer stays canonical, so history keeps one spelling whatever the format becomes.
    static func evaluate(
        _ query: String, rates: CurrencyRates?, format: CalcNumberFormat,
        lastAnswer: CalcValue? = nil
    ) -> CalcResult? {
        let region = RegionCurrency.code
        if let cache, cache.query == query, cache.stamp == rates?.fetchedAt, cache.region == region,
            cache.format == format, cache.lastAnswer == lastAnswer
        {
            return cache.result
        }
        let result = CalcEngine.evaluate(
            query, now: Date(), calendar: .current, rates: rates, region: region, format: format,
            lastAnswer: lastAnswer)
        cache = Cache(
            query: query, stamp: rates?.fetchedAt, region: region, format: format,
            lastAnswer: lastAnswer, result: result)
        return result
    }
}

/// The inline answer card above the app results; selectable like a row, Enter copies.
struct CalculatorCard: View {
    @Environment(AppCore.self) private var core
    @Environment(CurrencyRateStore.self) private var currencyRates
    let result: CalcResult
    let selected: Bool
    let onActivate: () -> Void

    var body: some View {
        let result = core.calcNumberFormat.localized(result)
        return Group {
            switch result.payload {
            case .value(let display, _):
                HStack(spacing: 0) {
                    LeadCardColumn(
                        text: CalcSyntax.highlighted(result.expression),
                        badge: result.sourceBadge)
                    Image(systemName: "arrow.right")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.tertiary)
                    LeadCardColumn(
                        text: CalcSyntax.highlighted(display), badge: result.targetBadge,
                        weight: .semibold)
                }
                .fixedSize(horizontal: false, vertical: true)
            case .error(let message):
                HStack(spacing: Theme.Spacing.md) {
                    if result.isCurrency, currencyRates.rates == nil,
                        currencyRates.isRefreshing || !currencyRates.refreshFailed
                    {
                        Text("Loading exchange rates…")
                    } else {
                        Image(systemName: "exclamationmark.triangle")
                            .symbolRenderingMode(.hierarchical)
                        Text(message)
                            .lineLimit(1)
                    }
                }
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.vertical, Theme.Spacing.xxxl)
        .contentShape(Rectangle())
        .onTapGesture(perform: onActivate)
        .overlay(alignment: .bottomTrailing) {
            if result.isCurrency { RatesFreshness() }
        }
        .leadCard(selected: selected)
    }
}

private struct RatesFreshness: View {
    @Environment(PaletteState.self) private var palette
    @Environment(CurrencyRateStore.self) private var currencyRates

    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeZone = .gmt
        formatter.dateStyle = .medium
        return formatter
    }()

    var body: some View {
        HStack(spacing: Theme.Spacing.xs) {
            if currencyRates.refreshFailed {
                Text("Refresh failed")
            }
            if let rates = currencyRates.rates {
                if let day = rates.asOf {
                    Text("Rates as of \(day, formatter: Self.formatter)")
                } else {
                    Text("Downloaded \(rates.fetchedAt, formatter: Self.formatter)")
                }
            }
            Button("Refresh Exchange Rates", systemImage: "arrow.clockwise") {
                Task { await currencyRates.refresh() }
            }
            .buttonStyle(.plain)
            .labelStyle(.iconOnly)
            .focusable(false)
            .disabled(currencyRates.isRefreshing)
            .symbolEffect(.rotate, options: .repeat(.continuous), isActive: currencyRates.isRefreshing)
            .help("Refresh Exchange Rates")
        }
        .font(Theme.Typography.compactKeyCap)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.trailing, Theme.Spacing.xl)
        .padding(.bottom, Theme.Spacing.sm)
        .task(id: palette.isVisible) {
            while palette.isVisible && !Task.isCancelled {
                await currencyRates.refreshIfNeeded()
                try? await Task.sleep(for: .seconds(currencyRates.refreshDelay()))
            }
        }
    }
}

/// Dims the words that join an expression, so the values they join read first.
private enum CalcSyntax {
    static func highlighted(_ text: String) -> AttributedString {
        var attributed = AttributedString()
        let words = text.split(separator: " ", omittingEmptySubsequences: false)
        // Rebuilt word by word, so a connector is only ever matched whole — `min` is not `in`.
        for (index, word) in words.enumerated() {
            if index > 0 { attributed.append(AttributedString(" ")) }
            var piece = AttributedString(String(word))
            if isConnector(word, at: index, of: words) {
                piece.foregroundColor = Theme.Colors.textTertiary
            }
            attributed.append(piece)
        }
        return attributed
    }

    /// `in` joins two units and follows one; in `10 in in cm` only the second joins.
    private static func isConnector(
        _ word: Substring, at index: Int, of words: [Substring]
    ) -> Bool {
        let lowered = word.lowercased()
        if connectors.contains(lowered) { return true }
        guard lowered == "in", index > 0, index + 1 < words.count else { return false }
        return words[index + 1].lowercased() != "in"
    }

    /// Words only, never a unit: `min` and `in` are also units, so they are matched by position.
    private static let connectors: Set<String> = [
        "to", "of", "off", "on", "as", "from", "ago", "at", "tip", "ratio", "average", "avg",
        "mean", "sum", "total", "round", "nearest", "and", "is", "what", "the", "next", "last",
        "plus", "minus", "times", "over", "divided", "multiplied", "by", "split", "between",
        "+", "-", "×", "÷", "^", "→", "->", "mod"
    ]
}

/// Actions menu for the card; only answers copy, so an error card is never passed one.
@MainActor
enum CalcActionsMenu {
    static func content(result: CalcResult, core: AppCore) -> PopoverMenuContent {
        var items = [
            PopoverMenuItem(title: "Copy Answer", systemImage: "doc.on.doc", shortcut: "↵") {
                core.calculatorCoordinator.copyCalculatorResult(result)
            }
        ]
        if result.canChain {
            items.append(
                PopoverMenuItem(
                    title: "Put Answer in Search Bar", systemImage: "text.cursor", shortcut: "⌘↵"
                ) {
                    core.calculatorCoordinator.putAnswerInSearchBar(result)
                })
        }
        items.append(
            PopoverMenuItem(
                title: "Copy Calculation", systemImage: "doc.on.doc.fill", shortcut: "⇧⌘↵"
            ) {
                core.calculatorCoordinator.copyCalculationWithExpression(result)
            })
        return PopoverMenuContent(
            header: core.calcNumberFormat.localizedExpression(result.expression), items: items)
    }
}
