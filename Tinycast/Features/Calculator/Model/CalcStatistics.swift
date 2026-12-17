import Foundation

enum CalcStatistics {
    static func evaluate(_ tokens: [CalcToken], query: String) -> CalcResult? {
        guard tokens.count >= 3, case .ident(let lead) = tokens[0], leads.contains(lead) else { return nil }
        for statistic in statistics where tokens.starts(with: statistic.head) {
            let items = splitList(tokens.dropFirst(statistic.head.count))
            guard items.count >= 2 else { return nil }
            let call =
                [.ident(statistic.function), .op(.open)] + items.joined(separator: [.comma]) + [.op(.close)]
            guard let value = CalcExpressionParser.value(call) else { return nil }
            return .phrase(query, .quantity(value), target: statistic.badge, isCurrency: value.isCurrency)
        }
        return nil
    }

    private struct Statistic {
        let head: [CalcToken]
        let function: String
        let badge: String
    }

    private static let statistics: [Statistic] = {
        let average = "Average"
        let sum = "Sum"
        let minimum = "Minimum"
        let maximum = "Maximum"
        let result = "Result"
        let rows: [(String, String, String)] = [
            ("average of", "average", average), ("avg of", "average", average),
            ("mean of", "average", average),
            ("midpoint between", "average", average), ("midpoint of", "average", average),
            ("halfway between", "average", average),
            ("sum of", "sum", sum), ("total of", "sum", sum),
            ("min of", "min", minimum), ("smaller of", "min", minimum), ("lesser of", "min", minimum),
            ("max of", "max", maximum), ("larger of", "max", maximum), ("greater of", "max", maximum),
            ("median of", "median", "Median"),
            ("count of", "count", "Count"),
            ("standard deviation of", "stddev", "Standard Deviation"),
            ("std dev of", "stddev", "Standard Deviation"),
            ("stddev of", "stddev", "Standard Deviation"),
            ("gcd of", "gcd", result), ("gcf of", "gcd", result),
            ("greatest common divisor of", "gcd", result), ("greatest common factor of", "gcd", result),
            ("lcm of", "lcm", result), ("lowest common multiple of", "lcm", result),
            ("least common multiple of", "lcm", result)
        ]
        return rows.map { phrase, function, badge in
            Statistic(
                head: phrase.split(separator: " ").map { .ident(String($0)) }, function: function,
                badge: badge)
        }
    }()

    private static let leads: Set<String> = Set(
        statistics.compactMap { statistic in
            guard case .ident(let name)? = statistic.head.first else { return nil }
            return name
        })

    private static func splitList(_ tokens: ArraySlice<CalcToken>) -> [[CalcToken]] {
        var items: [[CalcToken]] = []
        var current: [CalcToken] = []
        var depth = 0
        for token in tokens {
            if token == .op(.open) { depth += 1 }
            if token == .op(.close) { depth -= 1 }
            if depth == 0, token == .comma || token == .ident("and") {
                guard !current.isEmpty else { return [] }
                items.append(current)
                current = []
            } else {
                current.append(token)
            }
        }
        guard !current.isEmpty else { return [] }
        items.append(current)
        return items
    }
}
