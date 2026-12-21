import CryptoKit
import Foundation
import Security

typealias GoogleHTTPTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

enum GoogleOAuthError: Error, Equatable, Sendable, LocalizedError {
    case missingCredentials
    case missingRefreshToken
    case reauthorizationRequired
    case browserLaunchFailed
    case tokenExchangeFailed(Int)
    case malformedResponse

    var errorDescription: String? {
        switch self {
        case .missingCredentials:
            return "Import a Google OAuth client JSON in Calendar Settings first."
        case .missingRefreshToken:
            return "Google did not return a refresh token. Connect again."
        case .reauthorizationRequired:
            return "Google sign-in expired. Reconnect in Calendar Settings."
        case .browserLaunchFailed:
            return "Couldn't open the browser for Google sign-in."
        case .tokenExchangeFailed(let status):
            return "Google rejected the sign-in (HTTP \(status)). Try again."
        case .malformedResponse:
            return "Google sent a response Tinycast couldn't read."
        }
    }
}

/// The OAuth half of Google Tasks: PKCE, the browser hand-off, and the token endpoints.
struct GoogleOAuthClient: Sendable {
    struct PKCE: Equatable, Sendable {
        let verifier: String
        let challenge: String
    }

    struct TokenResponse: Equatable, Sendable {
        let accessToken: String
        let expiresIn: TimeInterval
        let refreshToken: String?
    }

    static let tasksScope = "https://www.googleapis.com/auth/tasks"

    static let defaultTransport: GoogleHTTPTransport = { request in
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw GoogleOAuthError.malformedResponse
        }
        return (data, http)
    }

    let transport: GoogleHTTPTransport

    init(transport: @escaping GoogleHTTPTransport = GoogleOAuthClient.defaultTransport) {
        self.transport = transport
    }

    // MARK: - Requests

    static func generatePKCE() -> PKCE {
        let verifier = base64URL(randomBytes(32))
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return PKCE(verifier: verifier, challenge: base64URL(Data(digest)))
    }

    static func generateState() -> String {
        base64URL(randomBytes(32))
    }

    /// Every key and value is escaped, so a `+` in a secret never arrives as a space.
    static func formEncoded(_ pairs: [(String, String)]) -> Data {
        let text = pairs
            .map { "\(percentEncode($0.0))=\(percentEncode($0.1))" }
            .joined(separator: "&")
        return Data(text.utf8)
    }

    static func authorizationURL(
        config: GoogleOAuthConfig,
        redirectURI: URL,
        state: String,
        pkce: PKCE,
        scope: String = tasksScope
    ) -> URL {
        let items = [
            URLQueryItem(name: "client_id", value: config.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        guard var components = URLComponents(url: config.authURI, resolvingAgainstBaseURL: false) else {
            return config.authURI
        }
        components.queryItems = (components.queryItems ?? []) + items
        return components.url ?? config.authURI
    }

    func exchangeCode(
        _ code: String,
        config: GoogleOAuthConfig,
        redirectURI: URL,
        pkceVerifier: String
    ) async throws -> TokenResponse {
        var pairs: [(String, String)] = [
            ("code", code),
            ("client_id", config.clientID),
            ("redirect_uri", redirectURI.absoluteString),
            ("grant_type", "authorization_code"),
            ("code_verifier", pkceVerifier),
        ]
        if let secret = config.clientSecret {
            pairs.append(("client_secret", secret))
        }
        return try await post(config.tokenURI, pairs: pairs)
    }

    func refreshAccessToken(
        refreshToken: String,
        config: GoogleOAuthConfig
    ) async throws -> TokenResponse {
        var pairs: [(String, String)] = [
            ("refresh_token", refreshToken),
            ("client_id", config.clientID),
            ("grant_type", "refresh_token"),
        ]
        if let secret = config.clientSecret {
            pairs.append(("client_secret", secret))
        }
        return try await post(config.tokenURI, pairs: pairs)
    }

    /// Best effort: a disconnect must succeed even with no network.
    func revokeToken(_ token: String, config: GoogleOAuthConfig) async {
        var request = URLRequest(url: config.revokeURI, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncoded([("token", token)])
        _ = try? await transport(request)
    }

    // MARK: - Wire

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private func post(_ url: URL, pairs: [(String, String)]) async throws -> TokenResponse {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Self.formEncoded(pairs)
        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else {
            if Self.errorCode(in: data) == "invalid_grant" {
                throw GoogleOAuthError.reauthorizationRequired
            }
            throw GoogleOAuthError.tokenExchangeFailed(response.statusCode)
        }
        return try Self.decodeToken(data)
    }

    private struct TokenPayload: Decodable {
        let accessToken: String?
        let expiresIn: TimeInterval?
        let refreshToken: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case expiresIn = "expires_in"
            case refreshToken = "refresh_token"
        }
    }

    private struct ErrorPayload: Decodable {
        let error: String?
    }

    private static func decodeToken(_ data: Data) throws -> TokenResponse {
        guard let payload = try? JSONDecoder().decode(TokenPayload.self, from: data) else {
            throw GoogleOAuthError.malformedResponse
        }
        let token = (payload.accessToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw GoogleOAuthError.malformedResponse }
        let lifetime = payload.expiresIn ?? 3600
        let refresh = payload.refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        return TokenResponse(
            accessToken: token,
            expiresIn: lifetime > 0 ? lifetime : 3600,
            refreshToken: (refresh?.isEmpty ?? true) ? nil : refresh)
    }

    private static func errorCode(in data: Data) -> String? {
        (try? JSONDecoder().decode(ErrorPayload.self, from: data))?.error
    }

    private static func percentEncode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            var generator = SystemRandomNumberGenerator()
            return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        }
        return Data(bytes)
    }
}
