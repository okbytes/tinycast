import Foundation

@MainActor
@Observable
final class CurrencyRateStore {
    typealias Download = @Sendable (URL) async throws -> Data

    private nonisolated static let endpoints = [
        URL(string: "https://latest.currency-api.pages.dev/v1/currencies/usd.min.json")!,
        URL(string: "https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@latest/v1/currencies/usd.min.json")!
    ]
    private static let refreshInterval: TimeInterval = 24 * 3600
    private static let retryInterval: TimeInterval = 30 * 60

    private(set) var rates: CurrencyRates?
    private var lastFailedAt: Date?
    var refreshFailed: Bool { lastFailedAt != nil && !isRefreshing }
    var isRefreshing: Bool { refreshTask != nil }

    private let fileURL: URL
    private let download: Download
    private var refreshTask: Task<Bool, Never>?

    init(
        fileURL: URL = AppPaths.caches().appendingPathComponent("currency-rates.json"),
        download: @escaping Download = CurrencyRateStore.body
    ) {
        self.fileURL = fileURL
        self.download = download
        guard let data = try? Data(contentsOf: fileURL),
            let cached = try? JSONDecoder().decode(CurrencyRates.self, from: data),
            CurrencyFeed.isUsable(cached), cached.asOf.map({ $0 <= Date.now }) ?? true
        else { return }
        rates = cached
    }

    func refreshIfNeeded(at now: Date = .now) async {
        guard refreshDelay(at: now) == 0 else { return }
        await refresh()
    }

    func refreshDelay(at now: Date = .now) -> TimeInterval {
        let age = rates.map { now.timeIntervalSince($0.fetchedAt) } ?? -1
        let freshness = rates?.asOf != nil && age >= 0 ? Self.refreshInterval - age : 0
        let retry = lastFailedAt.map { Self.retryInterval - now.timeIntervalSince($0) } ?? 0
        return max(0, freshness, retry)
    }

    @discardableResult
    func refresh() async -> Bool {
        if let refreshTask { return await refreshTask.value }
        let task = Task {
            defer { refreshTask = nil }
            let snapshot = await Self.fetch(download, since: rates?.asOf, cache: fileURL)
            guard let snapshot else {
                lastFailedAt = .now
                return false
            }
            lastFailedAt = nil
            rates = snapshot
            return true
        }
        refreshTask = task
        return await task.value
    }

    @concurrent
    private static func fetch(_ download: Download, since: Date?, cache: URL) async -> CurrencyRates? {
        for endpoint in endpoints {
            guard let data = try? await download(endpoint),
                let snapshot = try? CurrencyFeed.snapshot(data, now: .now),
                let day = snapshot.asOf, day >= (since ?? .distantPast)
            else { continue }
            if let encoded = try? JSONEncoder().encode(snapshot) {
                try? encoded.write(to: cache, options: .atomic)
            }
            return snapshot
        }
        return nil
    }

    private nonisolated static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    private nonisolated static func body(of url: URL) async throws -> Data {
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 10))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
