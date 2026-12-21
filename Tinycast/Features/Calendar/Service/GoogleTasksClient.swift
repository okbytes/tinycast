import Foundation

enum GoogleTasksAPIError: Error, Equatable, Sendable, LocalizedError {
    case unauthorized
    case rateLimited
    case serverError(Int)
    case requestFailed(Int)
    case malformedResponse

    var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "Google sign-in expired. Reconnect in Calendar Settings."
        case .rateLimited:
            return "Google Tasks is rate limiting Tinycast. Try again shortly."
        case .serverError(let status):
            return "Google Tasks is having trouble (HTTP \(status))."
        case .requestFailed(let status):
            return "Google Tasks rejected the request (HTTP \(status))."
        case .malformedResponse:
            return "Google Tasks sent a response Tinycast couldn't read."
        }
    }
}

/// The Tasks v1 REST half: paginated lists and tasks, plus completing one.
struct GoogleTasksClient: Sendable {
    static let maxPages = 20

    let transport: GoogleHTTPTransport

    init(transport: @escaping GoogleHTTPTransport = GoogleOAuthClient.defaultTransport) {
        self.transport = transport
    }

    func fetchTaskLists(accessToken: String) async throws -> [GoogleTaskList] {
        var lists: [GoogleTaskList] = []
        var pageToken: String?
        var seen: Set<String> = []
        for _ in 0..<Self.maxPages {
            let data = try await get(
                path: "users/@me/lists", query: [("maxResults", "100")], pageToken: pageToken,
                accessToken: accessToken)
            let page = try decode { try GoogleTasksFeed.decodeTaskLists(from: data) }
            lists += page.lists
            guard let next = page.nextPageToken, !seen.contains(next) else { break }
            seen.insert(next)
            pageToken = next
        }
        return lists
    }

    func fetchTasks(
        listID: String, listTitle: String, accessToken: String
    ) async throws -> [AgendaTask] {
        let path = "lists/\(Self.pathSegment(listID))/tasks"
        let query = [
            ("maxResults", "100"), ("showCompleted", "false"), ("showHidden", "false"),
            ("showDeleted", "false"),
        ]
        var tasks: [AgendaTask] = []
        var pageToken: String?
        var seen: Set<String> = []
        for _ in 0..<Self.maxPages {
            let data = try await get(
                path: path, query: query, pageToken: pageToken, accessToken: accessToken)
            let page = try decode {
                try GoogleTasksFeed.decodeTasks(from: data, listID: listID, listTitle: listTitle)
            }
            tasks += page.tasks
            guard let next = page.nextPageToken, !seen.contains(next) else { break }
            seen.insert(next)
            pageToken = next
        }
        return tasks
    }

    func completeTask(id: AgendaTask.ID, accessToken: String) async throws {
        let path = "lists/\(Self.pathSegment(id.listID))/tasks/\(Self.pathSegment(id.taskID))"
        var request = URLRequest(url: try url(path: path, query: []), timeoutInterval: 15)
        request.httpMethod = "PATCH"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"status":"completed"}"#.utf8)
        _ = try await send(request)
    }

    // MARK: - Wire

    private static let root = "https://tasks.googleapis.com/tasks/v1/"

    private func get(
        path: String, query: [(String, String)], pageToken: String?, accessToken: String
    ) async throws -> Data {
        var query = query
        if let pageToken {
            query.append(("pageToken", pageToken))
        }
        var request = URLRequest(url: try url(path: path, query: query), timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await send(request)
    }

    private func url(path: String, query: [(String, String)]) throws -> URL {
        guard var components = URLComponents(string: Self.root + path) else {
            throw GoogleTasksAPIError.malformedResponse
        }
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        guard let url = components.url else { throw GoogleTasksAPIError.malformedResponse }
        return url
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await transport(request)
        switch response.statusCode {
        case 200..<300:
            return data
        case 401:
            throw GoogleTasksAPIError.unauthorized
        case 429:
            throw GoogleTasksAPIError.rateLimited
        case 500..<600:
            throw GoogleTasksAPIError.serverError(response.statusCode)
        default:
            throw GoogleTasksAPIError.requestFailed(response.statusCode)
        }
    }

    private func decode<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch {
            throw GoogleTasksAPIError.malformedResponse
        }
    }

    /// Unreserved only, so a `/`, `?`, `#` or `%` in an id can never move the request elsewhere.
    private static func pathSegment(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }
}
