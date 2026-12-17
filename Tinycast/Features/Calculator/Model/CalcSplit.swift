import Foundation

enum CalcSplit {
    private struct Phrase {
        let amount: String
        let count: Int
    }

    private static let joiners: Set<String> = ["between", "among", "by", "into", "in"]
    private static let headcounts: Set<String> = [
        "people", "persons", "person", "ways", "way", "guests", "friends", "diners"
    ]

    static func mentions(_ tokens: [CalcToken]) -> Bool {
        tokens.contains { token in
            guard case .ident(let name) = token else { return false }
            return name == "split" || name == "between" || name == "among" || headcounts.contains(name)
        }
    }

    private static func parse(_ query: String) -> Phrase? {
        guard query.count <= 128 else { return nil }
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let lower = words.map { $0.lowercased() }
        guard words.count >= 3 else { return nil }

        if lower[0] == "split",
            let joiner = lower.indices.dropFirst(2).first(where: { joiners.contains(lower[$0]) })
        {
            return phrase(Array(words[1..<joiner]), Array(lower[(joiner + 1)...]))
        }
        if let marker = lower.indices.dropFirst().first(where: {
            ["split", "between", "among"].contains(lower[$0])
        }) {
            var tail = Array(lower[(marker + 1)...])
            if let first = tail.first, joiners.contains(first) { tail.removeFirst() }
            return phrase(Array(words[..<marker]), tail)
        }
        if let last = lower.last, headcounts.contains(last) {
            let amount = words.dropLast(2)
            let count = lower[lower.count - 2]
            if let op = amount.last, ["/", "÷", "over"].contains(op.lowercased()) {
                return phrase(Array(amount.dropLast()), [count])
            }
            if lower.dropLast(2).suffix(2).elementsEqual(["divided", "by"]) {
                return phrase(Array(amount.dropLast(2)), [count])
            }
        }
        return nil
    }

    private static func phrase(_ amount: [String], _ tail: [String]) -> Phrase? {
        var tail = tail
        if let last = tail.last, headcounts.contains(last) { tail.removeLast() }
        guard !amount.isEmpty, tail.count == 1, let count = Int(tail[0]), (1...10_000).contains(count)
        else { return nil }
        return Phrase(amount: amount.joined(separator: " "), count: count)
    }

    static func evaluate(_ query: String, rates: CurrencyRates?, region: String?) -> CalcResult? {
        guard let phrase = parse(query), let tokens = CalcTokenizer.tokenize(phrase.amount), !tokens.isEmpty
        else { return nil }
        let expression = query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let count = Double(phrase.count)
        if var share = CalcPercent.amount(tokens) {
            share.amount /= count
            return CalcResult(
                expression: expression, sourceBadge: "Expression",
                targetBadge: "Per Person", payload: .quantity(share),
                isCurrency: share.isCurrency)
        }
        let end = CalcQuantity.conversionTarget(tokens, from: 0, to: tokens.count)?.start ?? tokens.count
        let divided =
            [.op(.open)] + tokens[..<end] + [.op(.close), .op(.divide), .number(count)] + tokens[end...]
        guard
            let each = CalcQuantity.evaluate(
                divided, query: phrase.amount, rates: rates, region: region, preserveStandaloneUnit: true),
            each.canChain
        else { return nil }
        if !each.isActionable { return each.isCurrency ? each : nil }
        return CalcResult(
            expression: expression, sourceBadge: each.sourceBadge,
            targetBadge: "Per Person", payload: each.payload, isCurrency: each.isCurrency)
    }
}
