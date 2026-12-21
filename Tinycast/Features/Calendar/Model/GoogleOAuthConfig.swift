import Foundation

/// The desktop OAuth client Tinycast reads from a Google Cloud JSON download.
struct GoogleOAuthConfig: Codable, Equatable, Sendable {
    let clientID: String
    let clientSecret: String?
    let authURI: URL
    let tokenURI: URL
    let revokeURI: URL

    enum ParseError: Error, Equatable, Sendable, LocalizedError {
        case invalidJSON
        case unsupportedClientType
        case missingClientID
        case invalidEndpointURI

        var errorDescription: String? {
            switch self {
            case .invalidJSON:
                return "That file isn't a Google OAuth client JSON file."
            case .unsupportedClientType:
                return
                    "This is a Web application client. Download the JSON for a Desktop app client."
            case .missingClientID:
                return "This client JSON has no client ID."
            case .invalidEndpointURI:
                return "This client JSON names an endpoint Tinycast can't use."
            }
        }
    }

    static let defaultAuthURI = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let defaultTokenURI = URL(string: "https://oauth2.googleapis.com/token")!
    static let defaultRevokeURI = URL(string: "https://oauth2.googleapis.com/revoke")!

    static func parseDesktopClientJSON(_ data: Data) throws -> GoogleOAuthConfig {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ParseError.invalidJSON
        }
        guard let client = root["installed"] else {
            throw root["web"] != nil ? ParseError.unsupportedClientType : ParseError.invalidJSON
        }
        guard let fields = client as? [String: Any] else { throw ParseError.invalidJSON }

        let clientID = text(fields["client_id"]) ?? ""
        guard !clientID.isEmpty else { throw ParseError.missingClientID }
        let secret = text(fields["client_secret"]) ?? ""
        return GoogleOAuthConfig(
            clientID: clientID,
            clientSecret: secret.isEmpty ? nil : secret,
            authURI: try endpoint(fields["auth_uri"], default: defaultAuthURI),
            tokenURI: try endpoint(fields["token_uri"], default: defaultTokenURI),
            revokeURI: defaultRevokeURI)
    }

    var clientIDPreview: String {
        guard clientID.count > 24 else { return clientID }
        return "\(clientID.prefix(10))…\(clientID.suffix(12))"
    }

    private static func text(_ value: Any?) -> String? {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Omitted endpoints use Google's defaults; a malformed or non-HTTPS URI is rejected.
    private static func endpoint(_ value: Any?, default fallback: URL) throws -> URL {
        guard let value, !(value is NSNull) else { return fallback }
        guard let raw = text(value) else { throw ParseError.invalidEndpointURI }
        guard !raw.isEmpty else { return fallback }
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https",
            let host = url.host(), !host.isEmpty
        else { throw ParseError.invalidEndpointURI }
        return url
    }
}
