import AppKit
import Foundation

/// Google Tasks, read through OAuth. Inert until the user connects, so launch pays nothing.
@MainActor
@Observable
final class GoogleTasksStore {
    struct LoopbackSession: Sendable {
        let redirectURI: URL
        let waitForCallback: @Sendable () async throws -> GoogleLoopbackServer.CallbackResult
        let cancel: @Sendable () -> Void
    }

    typealias LoopbackStarter = @Sendable (String) async throws -> LoopbackSession

    private(set) var hasCredentials: Bool
    private(set) var clientIDPreview: String?
    private(set) var isConnected: Bool
    private(set) var isConnecting = false
    private(set) var isRefreshing = false
    private(set) var needsReauth = false
    private(set) var lastError: String?
    private(set) var taskLists: [GoogleTaskList] = []
    private(set) var tasks: [AgendaTask] = []
    private(set) var completingTaskIDs: Set<AgendaTask.ID> = []

    /// Fired whenever `tasks` changes, so the menu bar re-reads the agenda it carries.
    @ObservationIgnored var onChange: (() -> Void)?

    nonisolated static let defaultLoopback: LoopbackStarter = { state in
        let (server, wait) = try await GoogleLoopbackServer.start(expectedState: state)
        let redirectURI = server.redirectURI
        return LoopbackSession(
            redirectURI: redirectURI, waitForCallback: wait, cancel: { server.cancel() })
    }

    private static let configAccount = "oauth-client-config"
    private static let refreshTokenAccount = "oauth-refresh-token"
    private static let configuredKey = "googleTasksConfigured"
    private static let connectedKey = "googleTasksConnected"
    private static let clientIDPreviewKey = "googleTasksClientIDPreview"
    private static let hiddenListsKey = "hiddenGoogleTaskLists"

    /// Ten minutes normally; failures back off so a dead server is not hammered.
    private static let staleAfter: TimeInterval = 10 * 60
    private static let backoff: [TimeInterval] = [2 * 60, 5 * 60, 15 * 60, 30 * 60]

    private let defaults: UserDefaults
    private let secrets: GoogleSecretStorage
    private let oauth: GoogleOAuthClient
    private let client: GoogleTasksClient
    private let openBrowser: @MainActor (URL) -> Bool
    private let nowProvider: @Sendable () -> Date
    private let startLoopback: LoopbackStarter

    private var hiddenListIDs: Set<String>
    private var accessToken: String?
    private var accessTokenExpiry: Date?
    private var generation: UInt64 = 0
    private var completionGeneration: UInt64 = 0
    private var recentlyCompletedIDs: [AgendaTask.ID: UInt64] = [:]
    private var consecutiveFailures = 0
    private var refreshSequence: UInt64 = 0
    private var connectSequence: UInt64 = 0

    @ObservationIgnored private var refreshTask: Task<Bool, Never>?
    @ObservationIgnored private var connectTask: Task<Void, Error>?
    @ObservationIgnored private var activeLoopbackCancel: (@Sendable () -> Void)?
    @ObservationIgnored private var wakeObserver: NotificationToken?
    @ObservationIgnored private var lastReloadAt: Date?

    init(
        defaults: UserDefaults = .standard,
        secrets: GoogleSecretStorage = .keychain(),
        transport: @escaping GoogleHTTPTransport = GoogleOAuthClient.defaultTransport,
        openBrowser: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) },
        now: @escaping @Sendable () -> Date = Date.init,
        startLoopback: @escaping LoopbackStarter = GoogleTasksStore.defaultLoopback
    ) {
        self.defaults = defaults
        self.secrets = secrets
        self.openBrowser = openBrowser
        self.startLoopback = startLoopback
        nowProvider = now
        oauth = GoogleOAuthClient(transport: transport)
        client = GoogleTasksClient(transport: transport)
        hasCredentials = defaults.bool(forKey: Self.configuredKey)
        clientIDPreview = defaults.string(forKey: Self.clientIDPreviewKey)
        isConnected = defaults.bool(forKey: Self.connectedKey)
        hiddenListIDs = Set(defaults.stringArray(forKey: Self.hiddenListsKey) ?? [])
    }

    isolated deinit {
        refreshTask?.cancel()
        connectTask?.cancel()
        activeLoopbackCancel?()
    }

    // MARK: - Lifecycle

    func start() {
        guard isConnected, wakeObserver == nil else { return }
        observeWake()
        reloadIfStale(now: nowProvider())
    }

    func stop() {
        generation &+= 1
        refreshSequence &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        isRefreshing = false
        connectTask?.cancel()
        connectTask = nil
        activeLoopbackCancel?()
        wakeObserver = nil
        lastReloadAt = nil
        consecutiveFailures = 0
    }

    func reloadIfStale(now: Date) {
        guard isConnected, !needsReauth, !isRefreshing else { return }
        guard let lastReloadAt else { return requestRefresh() }
        guard Calendar.current.isDate(lastReloadAt, inSameDayAs: now) else { return requestRefresh() }
        guard now.timeIntervalSince(lastReloadAt) >= effectiveInterval else { return }
        requestRefresh()
    }

    private func requestRefresh() {
        Task { await self.refresh(force: false) }
    }

    private var effectiveInterval: TimeInterval {
        guard consecutiveFailures > 0 else { return Self.staleAfter }
        return Self.backoff[min(consecutiveFailures, Self.backoff.count) - 1]
    }

    // MARK: - Reading

    @discardableResult
    func refresh(force: Bool = false) async -> Bool {
        guard isConnected else { return false }
        if let existing = refreshTask {
            guard force else { return await existing.value }
            existing.cancel()
        }
        generation &+= 1
        refreshSequence &+= 1
        let sequence = refreshSequence
        isRefreshing = true
        let task = Task { [weak self] () -> Bool in
            guard let self else { return false }
            let result = await self.performRefresh()
            if self.refreshSequence == sequence {
                self.refreshTask = nil
                self.isRefreshing = false
            }
            return result
        }
        refreshTask = task
        return await task.value
    }

    private func performRefresh() async -> Bool {
        guard isConnected, !needsReauth else { return false }
        let startGeneration = generation
        let completionAtStart = completionGeneration
        do {
            let lists = try await fetchTaskLists()
            var fetched: [AgendaTask] = []
            for list in lists where !hiddenListIDs.contains(list.id) {
                fetched += try await fetchTasks(for: list)
            }
            guard startGeneration == generation, !Task.isCancelled else { return false }
            publish(lists: lists, tasks: fetched, completionAtStart: completionAtStart)
            return true
        } catch {
            guard startGeneration == generation, !Task.isCancelled else { return false }
            return fail(error)
        }
    }

    private func fetchTaskLists() async throws -> [GoogleTaskList] {
        let lists = try await withAccessToken { token in
            try await client.fetchTaskLists(accessToken: token)
        }
        return lists.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private func fetchTasks(for list: GoogleTaskList) async throws -> [AgendaTask] {
        try await withAccessToken { token in
            try await client.fetchTasks(listID: list.id, listTitle: list.title, accessToken: token)
        }
    }

    /// One retry on 401, because a cached access token can expire between two calls.
    private func withAccessToken<T: Sendable>(
        _ operation: (String) async throws -> T
    ) async throws -> T {
        let token = try await validAccessToken()
        do {
            return try await operation(token)
        } catch GoogleTasksAPIError.unauthorized {
            clearAccessToken()
            let fresh = try await validAccessToken()
            return try await operation(fresh)
        }
    }

    private func publish(
        lists: [GoogleTaskList], tasks fetched: [AgendaTask], completionAtStart: UInt64
    ) {
        // A task completed while this refresh was in flight must not come back with its stale page.
        let visible = fetched.filter { task in
            guard let completedAt = recentlyCompletedIDs[task.id] else { return true }
            return completedAt <= completionAtStart
        }
        let tasksChanged = visible != tasks
        let reauthChanged = needsReauth
        taskLists = lists
        tasks = visible
        // Entries recorded before this refresh began are already covered by its server snapshot.
        recentlyCompletedIDs = recentlyCompletedIDs.filter { $0.value > completionAtStart }
        consecutiveFailures = 0
        lastError = nil
        needsReauth = false
        lastReloadAt = nowProvider()
        if tasksChanged || reauthChanged {
            onChange?()
        }
    }

    private func fail(_ error: Error) -> Bool {
        if error as? GoogleOAuthError == .reauthorizationRequired {
            needsReauth = true
            clearAccessToken()
            lastError = GoogleOAuthError.reauthorizationRequired.errorDescription
            lastReloadAt = nowProvider()
            onChange?()
            return false
        }
        consecutiveFailures += 1
        lastError = Self.message(for: error)
        lastReloadAt = nowProvider()
        return false
    }

    private static func message(for error: Error) -> String {
        if let oauthError = error as? GoogleOAuthError, let text = oauthError.errorDescription {
            return text
        }
        if let apiError = error as? GoogleTasksAPIError, let text = apiError.errorDescription {
            return text
        }
        return "Couldn't reach Google Tasks. Check your connection and try again."
    }

    // MARK: - Tokens

    private func validAccessToken() async throws -> String {
        if let accessToken, let accessTokenExpiry, accessTokenExpiry > nowProvider() {
            return accessToken
        }
        guard let refreshToken = storedRefreshToken() else {
            throw GoogleOAuthError.missingRefreshToken
        }
        guard let config = try loadConfig() else { throw GoogleOAuthError.missingCredentials }
        let response = try await oauth.refreshAccessToken(refreshToken: refreshToken, config: config)
        cache(response)
        return response.accessToken
    }

    private func cache(_ response: GoogleOAuthClient.TokenResponse) {
        accessToken = response.accessToken
        // A minute early, so a token never expires mid-request.
        accessTokenExpiry = nowProvider().addingTimeInterval(max(0, response.expiresIn - 60))
    }

    private func clearAccessToken() {
        accessToken = nil
        accessTokenExpiry = nil
    }

    private func storedRefreshToken() -> String? {
        guard let data = try? secrets.load(Self.refreshTokenAccount),
            let token = String(bytes: data, encoding: .utf8), !token.isEmpty
        else { return nil }
        return token
    }

    private func loadConfig() throws -> GoogleOAuthConfig? {
        guard let data = try secrets.load(Self.configAccount) else { return nil }
        return try? JSONDecoder().decode(GoogleOAuthConfig.self, from: data)
    }

    // MARK: - Credentials

    func importCredentials(from data: Data) async throws {
        let config = try GoogleOAuthConfig.parseDesktopClientJSON(data)
        if isConnected, let current = try loadConfig(), current.clientID != config.clientID {
            await disconnect(revokeRemote: false)
        }
        guard let encoded = try? JSONEncoder().encode(config) else {
            throw GoogleOAuthError.malformedResponse
        }
        try secrets.save(encoded, Self.configAccount)
        hasCredentials = true
        clientIDPreview = config.clientIDPreview
        lastError = nil
        defaults.set(true, forKey: Self.configuredKey)
        defaults.set(config.clientIDPreview, forKey: Self.clientIDPreviewKey)
    }

    func removeCredentials() async {
        await disconnect(revokeRemote: true)
        try? secrets.delete(Self.configAccount)
        hasCredentials = false
        clientIDPreview = nil
        defaults.set(false, forKey: Self.configuredKey)
        defaults.removeObject(forKey: Self.clientIDPreviewKey)
    }

    // MARK: - Connecting

    func connect() async throws {
        connectTask?.cancel()
        connectSequence &+= 1
        let sequence = connectSequence
        let task = Task { [weak self] in
            guard let self else { throw CancellationError() }
            try await self.performConnect()
        }
        connectTask = task
        defer {
            if connectSequence == sequence {
                connectTask = nil
            }
        }
        try await task.value
    }

    private func performConnect() async throws {
        guard let config = try loadConfig() else { throw GoogleOAuthError.missingCredentials }
        isConnecting = true
        defer { isConnecting = false }
        let state = GoogleOAuthClient.generateState()
        let pkce = GoogleOAuthClient.generatePKCE()
        let session = try await startLoopback(state)
        activeLoopbackCancel = session.cancel
        defer { activeLoopbackCancel = nil }
        let url = GoogleOAuthClient.authorizationURL(
            config: config, redirectURI: session.redirectURI, state: state, pkce: pkce)
        guard openBrowser(url) else {
            session.cancel()
            throw GoogleOAuthError.browserLaunchFailed
        }
        let callback = try await session.waitForCallback()
        guard callback.state == state else { throw GoogleLoopbackServer.ServerError.stateMismatch }
        let tokens = try await oauth.exchangeCode(
            callback.code, config: config, redirectURI: session.redirectURI,
            pkceVerifier: pkce.verifier)
        guard let refreshToken = tokens.refreshToken, !refreshToken.isEmpty else {
            throw GoogleOAuthError.missingRefreshToken
        }
        try secrets.save(Data(refreshToken.utf8), Self.refreshTokenAccount)
        cache(tokens)
        isConnected = true
        needsReauth = false
        lastError = nil
        defaults.set(true, forKey: Self.connectedKey)
        observeWake()
        onChange?()
        await refresh(force: true)
    }

    func cancelConnect() {
        connectTask?.cancel()
        connectTask = nil
        activeLoopbackCancel?()
    }

    func disconnect(revokeRemote: Bool = true) async {
        generation &+= 1
        refreshSequence &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        isRefreshing = false
        connectTask?.cancel()
        connectTask = nil
        activeLoopbackCancel?()
        wakeObserver = nil
        let token = storedRefreshToken()
        let config = try? loadConfig()
        try? secrets.delete(Self.refreshTokenAccount)
        clearAccessToken()
        tasks = []
        taskLists = []
        completingTaskIDs = []
        recentlyCompletedIDs = [:]
        isConnected = false
        needsReauth = false
        lastError = nil
        lastReloadAt = nil
        consecutiveFailures = 0
        defaults.set(false, forKey: Self.connectedKey)
        onChange?()
        if revokeRemote, let token, let config {
            await oauth.revokeToken(token, config: config)
        }
    }

    // MARK: - Completing

    @discardableResult
    func completeTask(_ task: AgendaTask) async -> Bool {
        guard isConnected, !needsReauth, !completingTaskIDs.contains(task.id) else { return false }
        completingTaskIDs.insert(task.id)
        defer { completingTaskIDs.remove(task.id) }
        do {
            let token = try await validAccessToken()
            do {
                try await client.completeTask(id: task.id, accessToken: token)
            } catch GoogleTasksAPIError.unauthorized {
                clearAccessToken()
                let fresh = try await validAccessToken()
                try await client.completeTask(id: task.id, accessToken: fresh)
            }
        } catch {
            if error as? GoogleOAuthError == .reauthorizationRequired {
                needsReauth = true
                clearAccessToken()
                onChange?()
            }
            lastError = Self.message(for: error)
            return false
        }
        guard isConnected else { return false }
        completionGeneration &+= 1
        recentlyCompletedIDs[task.id] = completionGeneration
        tasks.removeAll { $0.id == task.id }
        onChange?()
        return true
    }

    // MARK: - Per-list switches

    func isEnabled(_ list: GoogleTaskList) -> Bool {
        !hiddenListIDs.contains(list.id)
    }

    func setEnabled(_ enabled: Bool, for list: GoogleTaskList) {
        if enabled {
            hiddenListIDs.remove(list.id)
        } else {
            hiddenListIDs.insert(list.id)
        }
        defaults.set(hiddenListIDs.sorted(), forKey: Self.hiddenListsKey)
        generation &+= 1
        if !enabled {
            tasks.removeAll { $0.id.listID == list.id }
            onChange?()
        }
        Task { await self.refresh(force: true) }
    }

    // MARK: - Wake

    private func observeWake() {
        guard wakeObserver == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        let token = center.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.refresh(force: false) }
        }
        wakeObserver = NotificationToken(token, center: center)
    }
}
