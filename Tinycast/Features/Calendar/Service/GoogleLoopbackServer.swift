import Foundation
import Network
import os

/// One-shot ephemeral 127.0.0.1 HTTP listener that receives a Google OAuth loopback redirect.
final class GoogleLoopbackServer: Sendable {
    struct CallbackResult: Equatable, Sendable {
        let code: String
        let state: String
    }

    enum ServerError: Error, Equatable, Sendable, LocalizedError {
        case failedToStart
        case timedOut
        case cancelled
        case oauthDenied(String)
        case stateMismatch
        case missingCode

        var errorDescription: String? {
            switch self {
            case .failedToStart:
                return "Could not open a local port for the Google sign-in redirect."
            case .timedOut:
                return "Google sign-in timed out."
            case .cancelled:
                return "Google sign-in was cancelled."
            case .oauthDenied(let reason):
                return "Google denied the sign-in request: \(reason)."
            case .stateMismatch:
                return "The sign-in redirect did not match this request."
            case .missingCode:
                return "The sign-in redirect did not include an authorization code."
            }
        }
    }

    enum RequestOutcome: Equatable, Sendable {
        case callback(CallbackResult)
        case ignored
        case malformed
        case failed(ServerError)
    }

    var redirectURI: URL {
        state.withLock { $0.redirectURI }
    }

    private struct State: Sendable {
        var redirectURI: URL
        var result: Outcome?
        var continuation: CallbackContinuation?
        var timeoutTask: Task<Void, Never>?
    }

    private typealias CallbackContinuation = CheckedContinuation<CallbackResult, Error>
    private typealias Outcome = Result<CallbackResult, Error>

    private static let maxRequestBytes = 8192

    private let listener: NWListener
    private let queue: DispatchQueue
    private let expectedState: String
    private let path: String
    private let state: OSAllocatedUnfairLock<State>

    private init(
        listener: NWListener, queue: DispatchQueue, placeholderURI: URL,
        expectedState: String, path: String
    ) {
        self.listener = listener
        self.queue = queue
        self.expectedState = expectedState
        self.path = path
        self.state = OSAllocatedUnfairLock(initialState: State(redirectURI: placeholderURI))
    }

    deinit {
        listener.cancel()
        state.withLock { $0.timeoutTask?.cancel() }
    }

    static func start(
        expectedState: String,
        path: String = "/oauth2callback",
        timeout: Duration = .seconds(300)
    ) async throws -> (server: GoogleLoopbackServer, waitForCallback: @Sendable () async throws -> CallbackResult) {
        let queue = DispatchQueue(label: "com.tinycast.google-tasks.loopback")
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        let listener: NWListener
        do {
            listener = try NWListener(using: params)
        } catch {
            throw ServerError.failedToStart
        }
        listener.newConnectionLimit = NWListener.InfiniteConnectionLimit
        guard let placeholderURI = URL(string: "http://127.0.0.1\(path)") else {
            listener.cancel()
            throw ServerError.failedToStart
        }
        let server = GoogleLoopbackServer(
            listener: listener,
            queue: queue,
            placeholderURI: placeholderURI,
            expectedState: expectedState,
            path: path
        )
        // NWListener fails with EINVAL if started without a newConnectionHandler.
        listener.newConnectionHandler = { [weak server] connection in
            server?.accept(connection)
        }
        let port: UInt16
        do {
            port = try await readyPort(of: listener, queue: queue)
        } catch {
            throw Task.isCancelled ? ServerError.cancelled : error
        }
        guard let redirectURI = URL(string: "http://127.0.0.1:\(port)\(path)") else {
            listener.cancel()
            throw ServerError.failedToStart
        }
        server.state.withLock { $0.redirectURI = redirectURI }
        server.activate(timeout: timeout)
        return (server, { try await server.waitForCallback() })
    }

    func cancel() {
        finish(.failure(ServerError.cancelled))
    }

    /// Pure so the HTTP request line can be tested without a socket.
    static func parseRequestLine(_ data: Data) -> String? {
        guard let terminator = data.range(of: Data("\r\n".utf8)) else { return nil }
        let line = data[data.startIndex..<terminator.lowerBound]
        guard !line.isEmpty else { return nil }
        return String(bytes: line, encoding: .utf8)
    }

    /// Pure so the redirect handling can be tested without a socket.
    static func outcome(forRequestLine line: String, expectedState: String, path: String) -> RequestOutcome {
        let parts = line.split(separator: " ")
        guard parts.count >= 2, let components = URLComponents(string: String(parts[1])) else {
            return .malformed
        }
        guard components.path == path else { return .ignored }
        let query = components.queryItems ?? []
        guard let receivedState = query.first(where: { $0.name == "state" })?.value, receivedState == expectedState else {
            return .failed(.stateMismatch)
        }
        if let denied = query.first(where: { $0.name == "error" })?.value {
            return .failed(.oauthDenied(denied))
        }
        guard let code = query.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            return .failed(.missingCode)
        }
        return .callback(CallbackResult(code: code, state: receivedState))
    }

    private static func readyPort(of listener: NWListener, queue: DispatchQueue) async throws -> UInt16 {
        let resumed = OSAllocatedUnfairLock<Bool>(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        guard let port = listener.port?.rawValue else {
                            resumeOnce(resumed, continuation, with: .failure(ServerError.failedToStart))
                            return
                        }
                        resumeOnce(resumed, continuation, with: .success(port))
                    case .failed, .cancelled:
                        resumeOnce(resumed, continuation, with: .failure(ServerError.failedToStart))
                    case .setup, .waiting:
                        break
                    @unknown default:
                        break
                    }
                }
                listener.start(queue: queue)
            }
        } onCancel: {
            listener.cancel()
        }
    }

    private static func resumeOnce<T: Sendable>(
        _ once: OSAllocatedUnfairLock<Bool>,
        _ continuation: CheckedContinuation<T, Error>,
        with result: Result<T, Error>
    ) {
        let isFirst = once.withLock { fired -> Bool in
            defer { fired = true }
            return !fired
        }
        guard isFirst else { return }
        continuation.resume(with: result)
    }

    private func activate(timeout: Duration) {
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.finish(.failure(ServerError.failedToStart))
            case .setup, .ready, .waiting:
                break
            @unknown default:
                break
            }
        }
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled else { return }
            self?.finish(.failure(ServerError.timedOut))
        }
        state.withLock { $0.timeoutTask = timeoutTask }
    }

    private func waitForCallback() async throws -> CallbackResult {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let settled = state.withLock { state -> Result<CallbackResult, Error>? in
                    guard let result = state.result else {
                        state.continuation = continuation
                        return nil
                    }
                    return result
                }
                if let settled {
                    continuation.resume(with: settled)
                }
            }
        } onCancel: {
            finish(.failure(ServerError.cancelled))
        }
    }

    private func finish(_ result: Outcome) {
        let pending = state.withLock { state -> (continuation: CallbackContinuation?, task: Task<Void, Never>?)? in
            guard state.result == nil else { return nil }
            state.result = result
            defer {
                state.continuation = nil
                state.timeoutTask = nil
            }
            return (state.continuation, state.timeoutTask)
        }
        guard let pending else { return }
        pending.task?.cancel()
        listener.cancel()
        pending.continuation?.resume(with: result)
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: Self.maxRequestBytes
        ) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var buffer = buffer
            if let data {
                buffer.append(data)
            }
            if error != nil || buffer.count > Self.maxRequestBytes {
                connection.cancel()
                return
            }
            if let line = Self.parseRequestLine(buffer) {
                self.handle(line: line, on: connection)
            } else if isComplete {
                connection.cancel()
            } else {
                self.receive(on: connection, buffer: buffer)
            }
        }
    }

    private func handle(line: String, on connection: NWConnection) {
        switch Self.outcome(forRequestLine: line, expectedState: expectedState, path: path) {
        case .callback(let result):
            respond(connection, status: 200, reason: "OK", html: Self.successHTML) { [weak self] in
                self?.finish(.success(result))
            }
        case .ignored:
            respond(connection, status: 404, reason: "Not Found", html: Self.errorHTML("Nothing here."))
        case .malformed:
            respond(connection, status: 400, reason: "Bad Request", html: Self.errorHTML("Malformed request."))
        case .failed(let error):
            let detail = error.errorDescription ?? "Sign-in failed."
            respond(connection, status: 400, reason: "Bad Request", html: Self.errorHTML(detail)) { [weak self] in
                self?.finish(.failure(error))
            }
        }
    }

    private func respond(
        _ connection: NWConnection,
        status: Int,
        reason: String,
        html: String,
        afterSend: (@Sendable () -> Void)? = nil
    ) {
        let head = "HTTP/1.1 \(status) \(reason)\r\n"
            + "Content-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(html.utf8.count)\r\n"
            + "Connection: close\r\n\r\n"
        connection.send(content: Data((head + html).utf8), completion: .contentProcessed { _ in
            connection.cancel()
            afterSend?()
        })
    }

    private static let successHTML = """
    <!doctype html>
    <html><head><meta charset="utf-8"><title>Tinycast</title></head>
    <body style="font: 15px -apple-system, sans-serif; margin: 48px;">
    <h1>Google Tasks connected</h1>
    <p>You can close this tab and return to Tinycast.</p>
    </body></html>
    """

    private static func errorHTML(_ message: String) -> String {
        """
        <!doctype html>
        <html><head><meta charset="utf-8"><title>Tinycast</title></head>
        <body style="font: 15px -apple-system, sans-serif; margin: 48px;">
        <h1>Sign-in failed</h1>
        <p>\(escapeHTML(message))</p>
        <p>Return to Tinycast and try again.</p>
        </body></html>
        """
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
