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
    private(set) var refreshFailed = false
    var isRefreshing: Bool { refreshTask != nil }

    private let fileURL: URL
    private let download: Download
    @ObservationIgnored private var pump: Task<Void, Never>?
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

    func start() {
        pump?.cancel()
        pump = Task { [weak self] in
            while !Task.isCancelled, let delay = self?.nextRefresh {
                if delay > 0 {
                    try? await Task.sleep(for: .seconds(delay))
                } else if await self?.refresh() == false {
                    try? await Task.sleep(for: .seconds(Self.retryInterval))
                }
            }
        }
    }

    /// Lazy refresh on currency demand, avoiding network traffic on cold launch.
    func refreshIfNeeded() async {
        guard nextRefresh == 0 else { return }
        _ = await refresh()
    }

    private var nextRefresh: TimeInterval {
        guard let rates, rates.asOf != nil else { return 0 }
        let age = Date.now.timeIntervalSince(rates.fetchedAt)
        return age < 0 ? 0 : max(0, Self.refreshInterval - age)
    }

    @discardableResult
    func refresh() async -> Bool {
        if let refreshTask { return await refreshTask.value }
        refreshFailed = false
        let task = Task {
            defer { refreshTask = nil }
            let snapshot = await Self.fetch(download, since: rates?.asOf, cache: fileURL)
            guard let snapshot else {
                refreshFailed = true
                return false
            }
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
