import Foundation

private actor Server {
    private var replies: [Data?]
    private(set) var requests: [URL] = []

    init(_ replies: [Data?]) {
        self.replies = replies
    }

    func download(_ url: URL) throws -> Data {
        requests.append(url)
        guard let value = replies.removeFirst() else { throw URLError(.notConnectedToInternet) }
        return value
    }
}

@main
struct CurrencyRateTests {
    private static let format = Date.ISO8601FormatStyle().year().month().day()

    static func payload(_ date: String, modify: (inout [String: Double]) -> Void = { _ in }) -> Data {
        var rates = Dictionary(uniqueKeysWithValues: CurrencyData.all.map { ($0.code.lowercased(), 1.0) })
        rates["eur"] = 0.9
        rates["btc"] = 1 / 20_000
        rates["eth"] = 0.0005
        rates["xyz"] = 20
        rates["clf"] = -1
        modify(&rates)
        guard let data = try? JSONSerialization.data(withJSONObject: ["date": date, "usd": rates]) else {
            preconditionFailure("Invalid rate fixture")
        }
        return data
    }

    static func validateFeed() throws {
        let now = try format.parse("2026-09-04")
        let day = "2026-09-03"
        let snapshot = try CurrencyFeed.snapshot(payload(day), now: now)
        precondition(snapshot.fetchedAt == now)
        precondition(snapshot.asOf == (try? format.parse(day)))
        precondition(snapshot.rate(for: "USD") == 1 && snapshot.rate(for: "EUR") == 0.9)
        precondition(snapshot.convert(1, from: "BTC", to: "USD") == 20_000)
        precondition(snapshot.convert(1, from: "BTC", to: "EUR") == 18_000)
        precondition(snapshot.rate(for: "XYZ") == nil && snapshot.rate(for: "CLF") == nil)
        for data in [
            Data(), payload("2026-02-30"), payload("2026-09-03Z"), payload("2026-09-05"),
            payload("2026-08-10"), payload(day) { $0["usd"] = 2 }, payload(day) { $0["btc"] = nil },
            payload(day) { $0["eur"] = 0 }, payload(day) { $0["jpy"] = -1 },
            payload(day) { $0 = $0.filter { ["usd", "gbp", "jpy", "eur", "btc", "eth"].contains($0.key) } }
        ] {
            precondition((try? CurrencyFeed.snapshot(data, now: now)) == nil)
        }
    }

    @MainActor
    static func main() async throws {
        try validateFeed()
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let today = format.format(.now)
        let recent = format.format(Date.now.addingTimeInterval(-86_400))
        let older = format.format(Date.now.addingTimeInterval(-2 * 86_400))
        let server = Server([
            Data(), payload(recent),
            nil, payload(older),
            payload(older), payload(today),
            nil, nil
        ])
        let store = CurrencyRateStore(fileURL: file) { try await server.download($0) }
        precondition(store.rates == nil)
        let concurrent = Task { await store.refresh() }
        let success = await store.refresh()
        let same = await concurrent.value
        precondition(success && same && !store.isRefreshing && !store.refreshFailed)
        let hosts = await server.requests.map(\.host)
        precondition(hosts == ["latest.currency-api.pages.dev", "cdn.jsdelivr.net"])
        let initial = try Data(contentsOf: file)
        let rates = store.rates
        precondition(rates?.asOf == (try? format.parse(recent)))
        precondition(CurrencyRateStore(fileURL: file).rates == rates)
        let stale = await store.refresh()
        precondition(!stale && store.refreshFailed && store.rates == rates)
        precondition((try? Data(contentsOf: file)) == initial)
        let recovered = await store.refresh()
        precondition(recovered && !store.refreshFailed && store.rates?.asOf == (try? format.parse(today)))
        let latest = store.rates
        let offline = await store.refresh()
        precondition(!offline && store.refreshFailed && !store.isRefreshing && store.rates == latest)
        precondition(CurrencyRateStore(fileURL: file).rates == latest)
        try Data("bad cache".utf8).write(to: file)
        let cold = Server([nil, nil, payload(today)])
        let uncached = CurrencyRateStore(fileURL: file) { try await cold.download($0) }
        precondition(uncached.rates == nil)
        await uncached.refreshIfNeeded()
        precondition(uncached.refreshFailed)
        await uncached.refreshIfNeeded(at: .now.addingTimeInterval(29 * 60))
        let attempts = await cold.requests.count
        precondition(attempts == 2 && uncached.refreshFailed)
        let manual = await uncached.refresh()
        precondition(manual && !uncached.refreshFailed && uncached.rates != nil)

        let expired = try CurrencyFeed.snapshot(payload(older), now: .now.addingTimeInterval(-2 * 86_400))
        try JSONEncoder().encode(expired).write(to: file)
        let retry = Server([nil, nil, payload(today)])
        let cached = CurrencyRateStore(fileURL: file) { try await retry.download($0) }
        await cached.refreshIfNeeded()
        await cached.refreshIfNeeded(at: .now.addingTimeInterval(29 * 60))
        precondition(cached.refreshFailed && cached.rates == expired)
        await cached.refreshIfNeeded(at: .now.addingTimeInterval(30 * 60))
        precondition(!cached.refreshFailed && cached.rates?.asOf == (try? format.parse(today)))
    }
}
