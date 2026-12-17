import Foundation

enum CurrencyFeed {
    private struct Payload: Decodable {
        let date: String
        let usd: [String: Double]
    }

    private static let codes = CurrencyData.all.map(\.code) + CalcCurrency.cryptoCodes
    private static let dateFormat = Date.ISO8601FormatStyle().year().month().day()

    static func snapshot(_ data: Data, now: Date) throws -> CurrencyRates {
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard let day = try? dateFormat.parse(payload.date), dateFormat.format(day) == payload.date,
            day <= now, now.timeIntervalSince(day) < 7 * 86_400
        else { throw URLError(.cannotParseResponse) }

        var rates: [String: Double] = [:]
        rates.reserveCapacity(codes.count)
        for code in codes {
            guard let rate = payload.usd[code.lowercased()], rate.isFinite, rate > 0 else { continue }
            rates[code] = rate
        }
        let result = CurrencyRates(base: "USD", rates: rates, fetchedAt: now, asOf: day)
        guard isUsable(result) else { throw URLError(.cannotParseResponse) }
        return result
    }

    static func isUsable(_ snapshot: CurrencyRates) -> Bool {
        // Reject partial publishes before they displace a working offline table.
        snapshot.base == "USD" && snapshot.rates["USD"] == 1 && snapshot.rates.count >= 150
            && ["EUR", "GBP", "JPY", "BTC", "ETH"].allSatisfy { snapshot.rate(for: $0) != nil }
    }
}
