// Google Tasks OAuth, REST pagination and the store's connection and completion state.
import CryptoKit
import Foundation
import os

@main
@MainActor
struct GoogleTasksTests {
    static var failures = 0
    static var passes = 0

    static let config = GoogleOAuthConfig(
        clientID: "client.apps.googleusercontent.com",
        clientSecret: "client-secret",
        authURI: GoogleOAuthConfig.defaultAuthURI,
        tokenURI: GoogleOAuthConfig.defaultTokenURI,
        revokeURI: GoogleOAuthConfig.defaultRevokeURI)

    static let tokenBody = Data(
        #"{"access_token":"access-1","expires_in":3600,"refresh_token":"refresh-1"}"#.utf8)
    static let refreshedBody = Data(#"{"access_token":"access-2","expires_in":3600}"#.utf8)

    static func main() async {
        pkce()
        formEncoding()
        authorizationURL()
        await tokenExchange()
        await liveLoopback()
        await tasksClient()
        await storeInert()
        await storeConnectAndToggle()
        await storeUnauthorizedRetry()
        await storeReauth()
        await storeCompleteTask()
        await storeDisconnect()
        await storeTransientFailure()

        print("\(passes)/\(passes + failures) passed")
        if failures > 0 { exit(1) }
    }

    // MARK: - OAuth client

    static func pkce() {
        let first = GoogleOAuthClient.generatePKCE()
        let second = GoogleOAuthClient.generatePKCE()
        expect(first != second, "two PKCE rounds differ")
        expect(first.verifier.count == 43, "32 bytes base64url without padding is 43 chars")
        let verifierOK = !first.verifier.contains("+") && !first.verifier.contains("/")
            && !first.verifier.contains("=")
        expect(verifierOK, "the verifier is base64url with no padding")
        let expected = Data(SHA256.hash(data: Data(first.verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        expect(first.challenge == expected, "the challenge is the S256 hash of the verifier")
        let challengeOK = !first.challenge.contains("+") && !first.challenge.contains("/")
            && !first.challenge.contains("=")
        expect(challengeOK, "the challenge is base64url with no padding")
        let state = GoogleOAuthClient.generateState()
        expect(state.count == 43, "the state is 32 random bytes")
        expect(state != GoogleOAuthClient.generateState(), "two states differ")
        let stateSafe = state.allSatisfy { character in
            character.isLetter || character.isNumber || character == "-" || character == "_"
        }
        expect(stateSafe, "the state is URL-safe")
    }

    static func formEncoding() {
        let body = GoogleOAuthClient.formEncoded([
            ("scope", "https://www.googleapis.com/auth/tasks"),
            ("client_secret", "a+b&c=d e"),
            ("redirect_uri", "http://127.0.0.1:1234/oauth2callback"),
            ("percent", "100%"),
        ])
        let encoded = text(body)
        expect(
            encoded.contains("scope=https%3A%2F%2Fwww.googleapis.com%2Fauth%2Ftasks"),
            "slashes and colons are escaped")
        expect(
            encoded.contains("client_secret=a%2Bb%26c%3Dd%20e"),
            "plus, ampersand, equals and space are escaped")
        expect(encoded.contains("percent=100%25"), "a percent is escaped")
        let parsed = form(body)
        expect(
            parsed["scope"] == "https://www.googleapis.com/auth/tasks",
            "form decoding round-trips a URL")
        expect(
            parsed["client_secret"] == "a+b&c=d e",
            "form decoding round-trips reserved characters")
        expect(parsed["percent"] == "100%", "form decoding round-trips a percent")
    }

    static func authorizationURL() {
        let redirect = URL(string: "http://127.0.0.1:4321/oauth2callback")!
        let pkce = GoogleOAuthClient.PKCE(verifier: "verifier", challenge: "challenge")
        let url = GoogleOAuthClient.authorizationURL(
            config: config, redirectURI: redirect, state: "state-1", pkce: pkce)
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let items = components.queryItems
        else {
            fail("the authorization URL does not parse")
            return
        }
        let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
        expect(
            components.scheme == "https" && components.host == "accounts.google.com",
            "it points at Google's auth endpoint")
        expect(values["client_id"] == config.clientID, "client_id is carried")
        expect(values["redirect_uri"] == redirect.absoluteString, "the loopback redirect is carried")
        expect(values["response_type"] == "code", "it asks for a code")
        expect(values["scope"] == GoogleOAuthClient.tasksScope, "the tasks scope is requested")
        expect(values["state"] == "state-1", "the caller's state is carried")
        expect(
            values["code_challenge"] == "challenge" && values["code_challenge_method"] == "S256",
            "PKCE S256 is requested")
        expect(
            values["access_type"] == "offline" && values["prompt"] == "consent",
            "offline access and consent force a refresh token")
        let custom = GoogleOAuthClient.authorizationURL(
            config: config, redirectURI: redirect, state: "s", pkce: pkce, scope: "scope-x")
        expect(custom.absoluteString.contains("scope=scope-x"), "an explicit scope wins")
    }

    static func tokenExchange() async {
        let redirect = URL(string: "http://127.0.0.1:4321/oauth2callback")!
        let tokenData = tokenBody
        let refreshedData = refreshedBody
        let fake = FakeGoogle { _ in (200, tokenData) }
        let client = GoogleOAuthClient(transport: fake.transport)
        let withSecret = try? await client.exchangeCode(
            "auth-code", config: config, redirectURI: redirect, pkceVerifier: "verifier-1")
        expect(withSecret?.accessToken == "access-1", "a code exchange returns the access token")
        expect(withSecret?.refreshToken == "refresh-1", "it returns the refresh token")
        expect(withSecret?.expiresIn == 3600, "it returns the lifetime")

        let first = await fake.snapshot().last
        let body = form(first?.httpBody ?? Data())
        expect(
            body["grant_type"] == "authorization_code" && body["code"] == "auth-code",
            "the exchange sends the code grant")
        expect(body["code_verifier"] == "verifier-1", "the PKCE verifier is sent")
        expect(body["redirect_uri"] == redirect.absoluteString, "the same redirect URI is sent")
        expect(body["client_secret"] == "client-secret", "a client with a secret sends it")
        expect(first?.httpMethod == "POST", "the token endpoint is POSTed")
        expect(
            first?.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded",
            "the body is form encoded")

        let publicConfig = GoogleOAuthConfig(
            clientID: "public-id", clientSecret: nil, authURI: GoogleOAuthConfig.defaultAuthURI,
            tokenURI: GoogleOAuthConfig.defaultTokenURI, revokeURI: GoogleOAuthConfig.defaultRevokeURI)
        let publicFake = FakeGoogle { _ in (200, refreshedData) }
        let publicClient = GoogleOAuthClient(transport: publicFake.transport)
        let publicResult = try? await publicClient.exchangeCode(
            "code-2", config: publicConfig, redirectURI: redirect, pkceVerifier: "verifier-2")
        expect(publicResult?.accessToken == "access-2", "a public client still exchanges")
        expect(publicResult?.refreshToken == nil, "an omitted refresh token stays nil")
        let publicBody = form(await publicFake.snapshot().last?.httpBody ?? Data())
        expect(!publicBody.keys.contains("client_secret"), "a client without a secret omits it")

        let refreshFake = FakeGoogle { _ in (200, refreshedData) }
        let refreshClient = GoogleOAuthClient(transport: refreshFake.transport)
        let refreshed = try? await refreshClient.refreshAccessToken(
            refreshToken: "refresh-1", config: config)
        expect(refreshed?.accessToken == "access-2", "a refresh returns a new access token")
        let refreshBody = form(await refreshFake.snapshot().last?.httpBody ?? Data())
        expect(
            refreshBody["grant_type"] == "refresh_token"
                && refreshBody["refresh_token"] == "refresh-1",
            "the refresh grant is sent")
        expect(refreshBody["client_secret"] == "client-secret", "the refresh sends the secret")

        let invalidFake = FakeGoogle { _ in (400, Data(#"{"error":"invalid_grant"}"#.utf8)) }
        let invalidClient = GoogleOAuthClient(transport: invalidFake.transport)
        let invalid = await failure {
            try await invalidClient.refreshAccessToken(refreshToken: "dead", config: config)
        }
        expect(
            invalid as? GoogleOAuthError == .reauthorizationRequired,
            "invalid_grant asks for reauthorization")

        let serverFake = FakeGoogle { _ in (503, Data(#"{"error":"temporarily_unavailable"}"#.utf8)) }
        let serverClient = GoogleOAuthClient(transport: serverFake.transport)
        let server = await failure {
            try await serverClient.exchangeCode(
                "c", config: config, redirectURI: redirect, pkceVerifier: "v")
        }
        expect(
            server as? GoogleOAuthError == .tokenExchangeFailed(503),
            "another token failure reports its status")

        let junkFake = FakeGoogle { _ in (200, Data("not json".utf8)) }
        let junk = await failure {
            try await GoogleOAuthClient(transport: junkFake.transport)
                .refreshAccessToken(refreshToken: "r", config: config)
        }
        expect(junk as? GoogleOAuthError == .malformedResponse, "non-JSON is malformed")
        let blankFake = FakeGoogle { _ in (200, Data(#"{"access_token":"  "}"#.utf8)) }
        let blank = await failure {
            try await GoogleOAuthClient(transport: blankFake.transport)
                .refreshAccessToken(refreshToken: "r", config: config)
        }
        expect(blank as? GoogleOAuthError == .malformedResponse, "a blank access token is malformed")
        let defaulted = try? await GoogleOAuthClient(
            transport: FakeGoogle { _ in (200, Data(#"{"access_token":"a"}"#.utf8)) }.transport
        ).refreshAccessToken(refreshToken: "r", config: config)
        expect(defaulted?.expiresIn == 3600, "a missing expires_in defaults to an hour")

        let revokeFake = FakeGoogle { _ in (200, Data()) }
        await GoogleOAuthClient(transport: revokeFake.transport).revokeToken(
            "refresh-1", config: config)
        let revokeRequest = await revokeFake.snapshot().last
        expect(
            revokeRequest?.url == config.revokeURI && revokeRequest?.httpMethod == "POST",
            "revoke POSTs to the revoke endpoint")
        expect(
            form(revokeRequest?.httpBody ?? Data())["token"] == "refresh-1",
            "revoke sends the token in the body")

        let failingRevoke = FakeGoogle { _ in throw URLError(.notConnectedToInternet) }
        await GoogleOAuthClient(transport: failingRevoke.transport).revokeToken(
            "refresh-1", config: config)
        expect(true, "a failing revoke never throws")
    }

    // MARK: - Loopback

    static func liveLoopback() async {
        let session = URLSession(configuration: .ephemeral)
        do {
            let state = "state-live"
            let (server, wait) = try await GoogleLoopbackServer.start(expectedState: state)
            let redirect = server.redirectURI
            let callback = Task { try await wait() }

            let favicon = URL(string: redirect.absoluteString.replacingOccurrences(
                of: "/oauth2callback", with: "/favicon.ico"))!
            let (_, faviconReply) = try await session.data(from: favicon)
            expect(
                (faviconReply as? HTTPURLResponse)?.statusCode == 404,
                "an unrelated path is a 404 and is ignored")
            expect(!callback.isCancelled, "the ignored path does not finish the callback")

            let valid = URL(
                string: redirect.absoluteString + "?code=auth-code&state=\(state)")!
            let (_, validReply) = try await session.data(from: valid)
            expect(
                (validReply as? HTTPURLResponse)?.statusCode == 200,
                "the valid callback answers 200")
            let result = try await callback.value
            expect(
                result.code == "auth-code" && result.state == state,
                "the callback carries the code and state")
        } catch {
            fail("live loopback round-trip threw \(error)")
        }

        do {
            let (server, wait) = try await GoogleLoopbackServer.start(expectedState: "expected")
            let wrong = URL(
                string: server.redirectURI.absoluteString + "?code=c&state=other")!
            let (_, wrongReply) = try await session.data(from: wrong)
            expect(
                (wrongReply as? HTTPURLResponse)?.statusCode == 400,
                "a mismatched state answers 400")
            let error = await failure { try await wait() }
            expect(
                error as? GoogleLoopbackServer.ServerError == .stateMismatch,
                "a mismatched state fails the callback")
        } catch {
            fail("state mismatch round-trip threw \(error)")
        }

        do {
            let (server, wait) = try await GoogleLoopbackServer.start(expectedState: "expected")
            server.cancel()
            let error = await failure { try await wait() }
            expect(
                error as? GoogleLoopbackServer.ServerError == .cancelled,
                "cancelling the server fails the callback")
        } catch {
            fail("cancel round-trip threw \(error)")
        }
    }

    // MARK: - Tasks client

    static func tasksClient() async {
        let listIDs = ["l1", "l2"]
        let firstLists = listsJSON([("l1", "Groceries")], next: "p2")
        let secondLists = listsJSON([("l2", "Work")])
        let firstTasks = tasksJSON([("t1", "Milk")], next: "p2")
        let secondTasks = tasksJSON([("t2", "Report")])
        let emptyTasks = tasksJSON([])
        let repeatedLists = listsJSON([("l1", "A")], next: "same")
        let fake = FakeGoogle { request in
            guard let url = request.url else { return (400, Data()) }
            if request.httpMethod == "PATCH" { return (200, Data("{}".utf8)) }
            if url.path.hasSuffix("/users/@me/lists") {
                let token = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "pageToken" }?.value
                if token == nil { return (200, firstLists) }
                return (200, secondLists)
            }
            let token = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "pageToken" }?.value
            if token == nil { return (200, firstTasks) }
            return (200, secondTasks)
        }
        let client = GoogleTasksClient(transport: fake.transport)
        let lists = (try? await client.fetchTaskLists(accessToken: "token-1")) ?? []
        expect(lists.map(\.id) == listIDs, "task lists paginate in order")
        expect(lists.map(\.title) == ["Groceries", "Work"], "each page keeps its titles")
        let listRequests = await fake.snapshot()
        expect(listRequests.count == 2, "two list pages are two requests")
        expect(
            listRequests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer token-1",
            "the list request carries the bearer token")
        let secondListURL = listRequests.last?.url?.absoluteString ?? ""
        expect(secondListURL.contains("pageToken=p2"), "the second page carries its token")
        expect(secondListURL.contains("maxResults=100"), "the page asks for a full page")

        let tasks = (try? await client.fetchTasks(
            listID: "l1", listTitle: "Groceries", accessToken: "token-1")) ?? []
        expect(tasks.map(\.id.taskID) == ["t1", "t2"], "tasks paginate in order")
        expect(tasks.allSatisfy { $0.listTitle == "Groceries" }, "tasks carry their list title")
        let taskRequests = await fake.snapshot()
        let firstTaskURL = taskRequests[2].url?.absoluteString ?? ""
        expect(firstTaskURL.contains("/lists/l1/tasks"), "the tasks URL names the list")
        for flag in ["showCompleted=false", "showHidden=false", "showDeleted=false"] {
            expect(firstTaskURL.contains(flag), "the tasks query sends \(flag)")
        }
        expect(
            taskRequests[3].url?.absoluteString.contains("pageToken=p2") == true,
            "the second task page carries its token")

        let before = await fake.requestCount()
        try? await client.completeTask(
            id: AgendaTask.ID(listID: "l1", taskID: "t1"), accessToken: "token-1")
        let patch = await fake.snapshot().last
        expect(await fake.requestCount() == before + 1, "completing a task is one request")
        expect(patch?.httpMethod == "PATCH", "completing a task PATCHes")
        expect(
            patch?.value(forHTTPHeaderField: "Authorization") == "Bearer token-1",
            "the PATCH carries the bearer token")
        expect(
            patch?.value(forHTTPHeaderField: "Content-Type") == "application/json",
            "the PATCH body is JSON")
        expect(
            text(patch?.httpBody ?? Data()) == #"{"status":"completed"}"#,
            "the PATCH marks the task completed")
        expect(
            patch?.url?.absoluteString.contains("/lists/l1/tasks/t1") == true,
            "the PATCH names the task")

        let escaping = FakeGoogle { _ in (200, emptyTasks) }
        let escapingClient = GoogleTasksClient(transport: escaping.transport)
        _ = try? await escapingClient.fetchTasks(
            listID: "a/b?c#d%e", listTitle: "Odd", accessToken: "t")
        let escaped = await escaping.snapshot().last?.url?.absoluteString ?? ""
        expect(
            escaped.contains("/lists/a%2Fb%3Fc%23d%25e/tasks"),
            "a list id is escaped into a single path segment")
        expect(!escaped.contains("?c#"), "an id can never introduce a query or fragment")
        _ = try? await escapingClient.completeTask(
            id: AgendaTask.ID(listID: "a/b", taskID: "t?1"), accessToken: "t")
        let escapedTask = await escaping.snapshot().last?.url?.absoluteString ?? ""
        expect(escapedTask.contains("/lists/a%2Fb/tasks/t%3F1"), "a task id is escaped too")

        let repeated = FakeGoogle { _ in (200, repeatedLists) }
        let repeatedClient = GoogleTasksClient(transport: repeated.transport)
        let looped = (try? await repeatedClient.fetchTaskLists(accessToken: "t")) ?? []
        expect(looped.count == 2, "a repeating page token stops pagination")
        expect(await repeated.requestCount() == 2, "a repeating token is not followed forever")

        let endless = FakeGoogle { _ in
            let body = Data(
                #"{"items":[{"id":"l1","title":"A"}],"nextPageToken":"\#(UUID().uuidString)"}"#.utf8)
            return (200, body)
        }
        let endlessClient = GoogleTasksClient(transport: endless.transport)
        _ = try? await endlessClient.fetchTaskLists(accessToken: "t")
        expect(
            await endless.requestCount() == GoogleTasksClient.maxPages,
            "pagination is capped at maxPages")

        let statuses: [(Int, GoogleTasksAPIError)] = [
            (401, .unauthorized), (429, .rateLimited), (503, .serverError(503)),
            (404, .requestFailed(404)),
        ]
        for (status, expected) in statuses {
            let failing = FakeGoogle { _ in (status, Data()) }
            let failingClient = GoogleTasksClient(transport: failing.transport)
            let error = await failure { try await failingClient.fetchTaskLists(accessToken: "t") }
            expect(error as? GoogleTasksAPIError == expected, "HTTP \(status) maps to \(expected)")
        }
        let junk = FakeGoogle { _ in (200, Data("not json".utf8)) }
        let junkClient = GoogleTasksClient(transport: junk.transport)
        let decodeError = await failure { try await junkClient.fetchTaskLists(accessToken: "t") }
        expect(
            decodeError as? GoogleTasksAPIError == .malformedResponse,
            "a page that is not JSON is malformed")
    }

    // MARK: - Store

    static func storeInert() async {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        let store = fixture.store
        store.start()
        store.reloadIfStale(now: fixture.clock.now)
        expect(fixture.secrets.loadCount == 0, "an unconnected store reads no secrets")
        expect(await fixture.fake.requestCount() == 0, "an unconnected store makes no requests")
        expect(!store.isConnected && !store.hasCredentials, "it reads as disconnected")
        expect(!store.isConnecting && !store.isRefreshing, "nothing is running")
        let refreshed = await store.refresh(force: true)
        expect(!refreshed, "a refresh without a connection does nothing")
        expect(await fixture.fake.requestCount() == 0, "that refresh makes no requests")
        expect(fixture.secrets.loadCount == 0, "that refresh reads no secrets")
        store.stop()
        expect(await fixture.fake.requestCount() == 0, "stop makes no requests")
    }

    static func storeConnectAndToggle() async {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        await fixture.backend.setup(
            lists: listsJSON([("l1", "Groceries"), ("l2", "Work")]),
            tasks: ["l1": tasksJSON([("t1", "Milk")]), "l2": tasksJSON([("t2", "Report")])])
        let store = fixture.store
        expect(!store.hasCredentials, "nothing is imported yet")
        do {
            try await store.importCredentials(from: configData(config))
        } catch {
            fail("importCredentials threw \(error)")
        }
        expect(
            store.hasCredentials && store.clientIDPreview == config.clientIDPreview,
            "import marks credentials and previews the client id")
        expect(fixture.defaults.bool(forKey: "googleTasksConfigured"), "the import marker persists")
        expect(
            fixture.secrets.value("oauth-client-config") != nil,
            "the config lands in secret storage")

        do {
            try await store.connect()
        } catch {
            fail("connect threw \(error)")
        }
        expect(fixture.opened.isSet, "connecting opens the browser")
        expect(store.isConnected && !store.isConnecting, "connect completes")
        expect(!store.needsReauth && store.lastError == nil, "a clean connect clears errors")
        expect(fixture.secrets.value("oauth-refresh-token") != nil, "the refresh token is stored")
        expect(store.taskLists.map(\.id) == ["l1", "l2"], "the initial fetch publishes lists")
        expect(store.tasks.map(\.id.taskID) == ["t1", "t2"], "the initial fetch publishes tasks")
        expect(fixture.counter.value > 0, "onChange fired for the first snapshot")
        expect(fixture.defaults.bool(forKey: "googleTasksConnected"), "the connection persists")

        guard let work = store.taskLists.first(where: { $0.id == "l2" }) else {
            fail("the Work list is missing")
            return
        }
        store.setEnabled(false, for: work)
        expect(!store.isEnabled(work), "the switch reads off")
        expect(store.tasks.map(\.id.taskID) == ["t1"], "disabling a list hides its tasks at once")
        expect(
            fixture.defaults.stringArray(forKey: "hiddenGoogleTaskLists") == ["l2"],
            "the toggle persists")
        await waitFor("the hidden list to stay out") { store.tasks.map(\.id.taskID) == ["t1"] }

        store.setEnabled(true, for: work)
        await waitFor("the list to come back") { store.tasks.map(\.id.taskID) == ["t1", "t2"] }
        expect(store.isEnabled(work), "the switch reads on again")
    }

    static func storeUnauthorizedRetry() async {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        await fixture.backend.setup(
            lists: listsJSON([("l1", "Groceries")]), tasks: ["l1": tasksJSON([("t1", "Milk")])])
        let store = fixture.store
        try? await store.importCredentials(from: configData(config))
        try? await store.connect()
        expect(store.isConnected, "connected before the retry case")
        expect(await fixture.backend.tokenRequests == 1, "the code exchange was the only token call")

        await fixture.backend.setTokenData(refreshedBody)
        await fixture.backend.rejectNextListsRequest()
        let refreshed = await store.refresh(force: true)
        expect(refreshed, "a 401 is retried and succeeds")
        expect(await fixture.backend.tokenRequests == 2, "the 401 refreshes the token exactly once")
        let requests = await fixture.fake.snapshot()
        let lastList = requests.last { $0.url?.path.hasSuffix("/users/@me/lists") == true }
        expect(
            lastList?.value(forHTTPHeaderField: "Authorization") == "Bearer access-2",
            "the retry uses the fresh access token")
        expect(store.tasks.map(\.id.taskID) == ["t1"], "the retried fetch still publishes")
        expect(store.lastError == nil, "a recovered retry reports no error")
    }

    static func storeReauth() async {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        await fixture.backend.setup(
            lists: listsJSON([("l1", "Groceries")]), tasks: ["l1": tasksJSON([("t1", "Milk")])])
        let store = fixture.store
        try? await store.importCredentials(from: configData(config))
        try? await store.connect()
        expect(store.tasks.count == 1, "a snapshot before the sign-in expires")

        await fixture.backend.rejectNextListsRequest()
        await fixture.backend.setTokenError("invalid_grant")
        let before = await fixture.fake.requestCount()
        let refreshed = await store.refresh(force: true)
        expect(!refreshed, "an invalid_grant refresh fails")
        expect(store.needsReauth, "invalid_grant asks for reauthorization")
        expect(
            store.lastError == "Google sign-in expired. Reconnect in Calendar Settings.",
            "the message names the fix")
        expect(store.tasks.map(\.id.taskID) == ["t1"], "the last good snapshot is kept")
        let afterFailure = await fixture.fake.requestCount()
        expect(afterFailure == before + 2, "the 401 and the token attempt are the only requests")

        fixture.clock.now = fixture.clock.now.addingTimeInterval(3600)
        store.reloadIfStale(now: fixture.clock.now)
        expect(await store.refresh() == false, "a refresh is refused while reauthorization is needed")
        expect(await fixture.fake.requestCount() == afterFailure, "no retry fires after invalid_grant")
    }

    static func storeCompleteTask() async {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        await fixture.backend.setup(
            lists: listsJSON([("l1", "Groceries")]),
            tasks: ["l1": tasksJSON([("t1", "Milk"), ("t2", "Bread")])])
        let store = fixture.store
        try? await store.importCredentials(from: configData(config))
        try? await store.connect()
        expect(store.tasks.count == 2, "two tasks before completing")

        let patchRelease = Gate()
        await fixture.backend.gatePatches(patchRelease)
        guard let bread = store.tasks.first(where: { $0.id.taskID == "t2" }) else {
            fail("the second task is missing")
            return
        }
        let first = Task { await store.completeTask(bread) }
        await waitFor("the completion request") { await fixture.backend.patchRequested }
        let second = await store.completeTask(bread)
        expect(!second, "a second completion of the same task is refused")
        expect(store.completingTaskIDs.contains(bread.id), "the task reads as completing")
        await patchRelease.release()
        expect(await first.value, "the first completion succeeds")
        expect(store.tasks.map(\.id.taskID) == ["t1"], "the completed task leaves at once")
        expect(store.completingTaskIDs.isEmpty, "the completing set is emptied")
        expect(fixture.counter.value > 1, "onChange fired for the completion")

        await fixture.backend.setup(
            lists: listsJSON([("l1", "Groceries")]), tasks: ["l1": tasksJSON([("t1", "Milk")])])
        let listsRelease = Gate()
        await fixture.backend.gateLists(listsRelease)
        let inFlight = Task { await store.refresh(force: true) }
        await waitFor("the lists request") { await fixture.backend.listsRequested }
        guard let milk = store.tasks.first(where: { $0.id.taskID == "t1" }) else {
            fail("the first task is missing")
            return
        }
        expect(await store.completeTask(milk), "a task completes while a refresh is in flight")
        expect(store.tasks.isEmpty, "the completed task leaves the snapshot")
        await listsRelease.release()
        expect(await inFlight.value, "the in-flight refresh still lands")
        expect(store.tasks.isEmpty, "a refresh begun before the completion cannot resurrect it")
    }

    static func storeDisconnect() async {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        await fixture.backend.setup(
            lists: listsJSON([("l1", "Groceries")]), tasks: ["l1": tasksJSON([("t1", "Milk")])])
        let store = fixture.store
        try? await store.importCredentials(from: configData(config))
        try? await store.connect()
        expect(store.tasks.count == 1 && store.taskLists.count == 1, "a snapshot before disconnecting")

        let listsRelease = Gate()
        await fixture.backend.gateLists(listsRelease)
        let inFlight = Task { await store.refresh(force: true) }
        await waitFor("the lists request") { await fixture.backend.listsRequested }

        await store.disconnect()
        expect(!store.isConnected && !store.needsReauth, "disconnect clears the connection")
        expect(store.tasks.isEmpty && store.taskLists.isEmpty, "disconnect clears the snapshot")
        expect(fixture.secrets.value("oauth-refresh-token") == nil, "the refresh token is deleted")
        expect(
            fixture.secrets.value("oauth-client-config") != nil,
            "the imported credentials are kept, so reconnecting is one click")
        expect(store.hasCredentials, "the store still has credentials")
        expect(!fixture.defaults.bool(forKey: "googleTasksConnected"), "the marker is cleared")
        expect(await fixture.backend.revokeRequests == 1, "disconnect revokes the token")

        await listsRelease.release()
        expect(await inFlight.value == false, "the in-flight refresh is discarded")
        expect(store.tasks.isEmpty, "a late refresh cannot repopulate a disconnected store")
    }

    static func storeTransientFailure() async {
        let fixture = makeFixture()
        defer { fixture.cleanUp() }
        await fixture.backend.setup(
            lists: listsJSON([("l1", "Groceries")]), tasks: ["l1": tasksJSON([("t1", "Milk")])])
        let store = fixture.store
        try? await store.importCredentials(from: configData(config))
        try? await store.connect()
        expect(store.tasks.count == 1, "a snapshot before going offline")
        let snapshot = store.tasks
        let lists = store.taskLists
        let start = fixture.clock.now

        await fixture.backend.setOffline(true)
        expect(await store.refresh(force: true) == false, "an offline refresh fails")
        expect(store.tasks == snapshot && store.taskLists == lists, "the last good snapshot survives")
        expect(store.lastError != nil, "the failure is reported")
        expect(!store.needsReauth, "an offline failure is not a reauthorization")

        let afterFailure = await fixture.fake.requestCount()
        fixture.clock.now = start.addingTimeInterval(60)
        store.reloadIfStale(now: fixture.clock.now)
        expect(
            await fixture.fake.requestCount() == afterFailure,
            "the first failure waits two minutes")

        fixture.clock.now = start.addingTimeInterval(121)
        store.reloadIfStale(now: fixture.clock.now)
        await waitFor("the backoff retry") { await fixture.fake.requestCount() > afterFailure }
        await waitFor("the retry to finish") { !store.isRefreshing }
        let retried = await fixture.fake.requestCount()
        expect(retried > afterFailure, "the retry did run")
        expect(store.tasks == snapshot, "the failed retry keeps the snapshot too")

        fixture.clock.now = start.addingTimeInterval(200)
        store.reloadIfStale(now: fixture.clock.now)
        expect(
            await fixture.fake.requestCount() == retried,
            "two failures push the next attempt to five minutes")

        await fixture.backend.setOffline(false)
        fixture.clock.now = start.addingTimeInterval(422)
        store.reloadIfStale(now: fixture.clock.now)
        await waitFor("recovery") { store.lastError == nil && store.tasks == snapshot }
        expect(store.tasks == snapshot, "a recovery restores the same snapshot")
        expect(store.taskLists == lists, "and its lists")
    }

    // MARK: - Helpers

    static func waitFor(_ label: String, _ condition: @MainActor () async -> Bool) async {
        for _ in 0..<400 {
            if await condition() {
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        fail("timed out waiting for \(label)")
    }

    static func failure<T>(_ body: () async throws -> T) async -> Error? {
        do {
            _ = try await body()
            return nil
        } catch {
            return error
        }
    }

    static func expect(_ condition: Bool, _ label: String) {
        if condition {
            passes += 1
        } else {
            fail(label)
        }
    }

    static func fail(_ label: String) {
        print("FAIL: \(label)")
        failures += 1
    }

    static func text(_ data: Data) -> String {
        String(bytes: data, encoding: .utf8) ?? ""
    }

    static func form(_ body: Data) -> [String: String] {
        var result: [String: String] = [:]
        for pair in text(body).split(separator: "&", omittingEmptySubsequences: false) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0]).removingPercentEncoding ?? String(parts[0])
            let raw = parts.count > 1 ? String(parts[1]) : ""
            result[key] = raw.removingPercentEncoding ?? raw
        }
        return result
    }

    static func configData(_ config: GoogleOAuthConfig) -> Data {
        var installed: [String: Any] = [
            "client_id": config.clientID,
            "auth_uri": config.authURI.absoluteString,
            "token_uri": config.tokenURI.absoluteString,
        ]
        if let secret = config.clientSecret {
            installed["client_secret"] = secret
        }
        return json(["installed": installed])
    }

    static func json(_ object: [String: Any]) -> Data {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else {
            preconditionFailure("Could not encode fixture")
        }
        return data
    }

    static func listsJSON(_ lists: [(String, String)], next: String? = nil) -> Data {
        var object: [String: Any] = ["items": lists.map { ["id": $0.0, "title": $0.1] }]
        if let next { object["nextPageToken"] = next }
        return json(object)
    }

    static func tasksJSON(_ tasks: [(String, String)], next: String? = nil) -> Data {
        var object: [String: Any] = ["items": tasks.map { ["id": $0.0, "title": $0.1] }]
        if let next { object["nextPageToken"] = next }
        return json(object)
    }

    actor Backend {
        private(set) var listsData = Data(#"{"items":[]}"#.utf8)
        private(set) var tasksByList: [String: Data] = [:]
        var tokenData = Data(
            #"{"access_token":"access-1","expires_in":3600,"refresh_token":"refresh-1"}"#.utf8)
        var tokenError: String?
        private(set) var tokenRequests = 0
        private(set) var revokeRequests = 0
        private var unauthorizedLists = 0
        private var offline = false
        private(set) var listsRequested = false
        private(set) var patchRequested = false
        private var listsGate: Gate?
        private var patchGate: Gate?

        func setup(lists: Data, tasks: [String: Data]) {
            listsData = lists
            tasksByList = tasks
        }

        func setTokenData(_ data: Data) {
            tokenData = data
        }

        func setTokenError(_ error: String?) {
            tokenError = error
        }

        func rejectNextListsRequest() {
            unauthorizedLists += 1
        }

        func setOffline(_ value: Bool) {
            offline = value
        }

        func gateLists(_ release: Gate) {
            listsRequested = false
            listsGate = release
        }

        func gatePatches(_ release: Gate) {
            patchRequested = false
            patchGate = release
        }

        func handle(_ request: URLRequest) async throws -> FakeGoogle.Reply {
            guard let url = request.url else { return (400, Data()) }
            switch url.path {
            case "/token":
                tokenRequests += 1
                if let tokenError {
                    return (400, Data(#"{"error":"\#(tokenError)"}"#.utf8))
                }
                return (200, tokenData)
            case "/revoke":
                revokeRequests += 1
                return (200, Data())
            default:
                break
            }
            if offline { throw URLError(.notConnectedToInternet) }
            if request.httpMethod == "PATCH" {
                patchRequested = true
                if let patchGate { await patchGate.wait() }
                return (200, Data("{}".utf8))
            }
            if url.path.hasSuffix("/users/@me/lists") {
                if unauthorizedLists > 0 {
                    unauthorizedLists -= 1
                    return (401, Data())
                }
                listsRequested = true
                if let listsGate { await listsGate.wait() }
                return (200, listsData)
            }
            let listID = url.path.split(separator: "/").dropLast().last.map(String.init) ?? ""
            return (200, tasksByList[listID] ?? Data(#"{"items":[]}"#.utf8))
        }
    }

    final class Counter: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: 0)

        var value: Int { state.withLock { $0 } }
        func bump() { state.withLock { $0 += 1 } }
    }

    struct StoreFixture {
        let store: GoogleTasksStore
        let backend: Backend
        let fake: FakeGoogle
        let secrets: FakeSecrets
        let clock: TestClock
        let defaults: UserDefaults
        let suiteName: String
        let cancelled: Flag
        let opened: Flag
        let counter: Counter

        func cleanUp() {
            defaults.removePersistentDomain(forName: suiteName)
        }
    }

    static func makeFixture(
        browserOpens: Bool = true, stateOverride: String? = nil,
        loopbackFailure: GoogleLoopbackServer.ServerError? = nil
    ) -> StoreFixture {
        let suiteName = "tinycast.google-tasks-test.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("Could not make isolated defaults")
        }
        let backend = Backend()
        let fake = FakeGoogle { request in try await backend.handle(request) }
        let secrets = FakeSecrets()
        let clock = TestClock()
        let cancelled = Flag()
        let opened = Flag()
        let counter = Counter()
        let store = GoogleTasksStore(
            defaults: defaults,
            secrets: secrets.storage,
            transport: fake.transport,
            openBrowser: { _ in
                opened.set()
                return browserOpens
            },
            now: { clock.now },
            startLoopback: { state in
                GoogleTasksStore.LoopbackSession(
                    redirectURI: URL(string: "http://127.0.0.1:5555/oauth2callback")!,
                    waitForCallback: {
                        if let loopbackFailure { throw loopbackFailure }
                        return GoogleLoopbackServer.CallbackResult(
                            code: "auth-code", state: stateOverride ?? state)
                    },
                    cancel: { cancelled.set() })
            })
        store.onChange = { counter.bump() }
        return StoreFixture(
            store: store, backend: backend, fake: fake, secrets: secrets, clock: clock,
            defaults: defaults, suiteName: suiteName, cancelled: cancelled, opened: opened,
            counter: counter)
    }

    actor FakeGoogle {
        typealias Reply = (status: Int, body: Data)
        typealias Handler = @Sendable (URLRequest) async throws -> Reply

        private var handler: Handler
        private(set) var requests: [URLRequest] = []

        init(handler: @escaping Handler) {
            self.handler = handler
        }

        nonisolated var transport: GoogleHTTPTransport {
            { request in try await self.reply(to: request) }
        }

        func setHandler(_ handler: @escaping Handler) {
            self.handler = handler
        }

        func reply(to request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            let handler = self.handler
            let (status, body) = try await handler(request)
            guard let url = request.url,
                let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)
            else { throw URLError(.badServerResponse) }
            return (body, response)
        }

        func snapshot() -> [URLRequest] { requests }
        func requestCount() -> Int { requests.count }
    }

    final class FakeSecrets: Sendable {
        private let items = OSAllocatedUnfairLock(initialState: [String: Data]())
        private let loads = OSAllocatedUnfairLock(initialState: 0)

        var loadCount: Int { loads.withLock { $0 } }

        var storage: GoogleSecretStorage {
            GoogleSecretStorage(
                load: { account in
                    self.loads.withLock { $0 += 1 }
                    return self.items.withLock { $0[account] }
                },
                save: { data, account in
                    self.items.withLock { $0[account] = data }
                },
                delete: { account in
                    self.items.withLock { $0[account] = nil }
                })
        }

        func value(_ account: String) -> Data? {
            items.withLock { $0[account] }
        }
    }

    final class TestClock: Sendable {
        private let state = OSAllocatedUnfairLock(
            initialState: Date(timeIntervalSinceReferenceDate: 0))

        var now: Date {
            get { state.withLock { $0 } }
            set { state.withLock { $0 = newValue } }
        }
    }

    final class Flag: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: false)

        var isSet: Bool { state.withLock { $0 } }
        func set() { state.withLock { $0 = true } }
    }

    actor Gate {
        private var released = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func release() {
            released = true
            for waiter in waiters {
                waiter.resume()
            }
            waiters.removeAll()
        }

        func wait() async {
            guard !released else { return }
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
    }
}
