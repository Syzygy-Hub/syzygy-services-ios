import Foundation
import SyzygyFoundation

/// How `SyzygyAuthProvider` refreshes tokens (`grant_type=refresh_token`).
public struct TokenRefreshConfig: Sendable {
    /// The request body encoding.
    public enum Encoding: Sendable {
        /// `application/x-www-form-urlencoded` (default).
        case form
        /// `application/json` with the same fields.
        case json
    }

    public let endpoint: String
    public let clientId: String?
    public let extraParameters: [String: String]
    public let encoding: Encoding

    public init(
        endpoint: String,
        clientId: String? = nil,
        extraParameters: [String: String] = [:],
        encoding: Encoding = .form
    ) {
        self.endpoint = endpoint
        self.clientId = clientId
        self.extraParameters = extraParameters
        self.encoding = encoding
    }

    /// Builds the refresh request. Extra parameters cannot replace the standard fields.
    func request(refreshToken: String) throws -> NetworkRequest {
        var fields = [("grant_type", "refresh_token"), ("refresh_token", refreshToken)]
        if let clientId { fields.append(("client_id", clientId)) }
        let reserved = Set(fields.map(\.0))
        fields += extraParameters.filter { !reserved.contains($0.key) }
            .sorted { $0.key < $1.key }
            .map { ($0.key, $0.value) }

        let body: Data
        let contentType: String
        switch encoding {
        case .form:
            contentType = "application/x-www-form-urlencoded"
            body = Data(fields.map { "\(Self.escape($0.0))=\(Self.escape($0.1))" }.joined(separator: "&").utf8)
        case .json:
            contentType = "application/json"
            body = try JSONSerialization.data(withJSONObject: Dictionary(uniqueKeysWithValues: fields))
        }
        return NetworkRequest(
            url: endpoint,
            method: .post,
            headers: ["Content-Type": contentType, "Accept": "application/json"],
            body: body
        )
    }

    private static func escape(_ value: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// Parses a token response. A missing `refresh_token` keeps `previous`.
    static func token(
        from data: Data, keeping previous: String, now: SyzygyTimestamp = .now()
    ) throws -> AuthToken {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String, !access.isEmpty else {
            throw AuthProviderError.invalidRefreshResponse
        }
        let refresh = (json["refresh_token"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        var expiresAt: SyzygyTimestamp?
        let raw = json["expires_in"]
        let seconds: Double?
        if let text = raw as? String {
            seconds = Double(text)
        } else if let number = raw as? NSNumber, !ConfigValue.isBool(number) {
            seconds = number.doubleValue
        } else {
            seconds = nil
        }
        if let seconds, seconds.isFinite, abs(seconds) < 1e12 {
            expiresAt = SyzygyTimestamp(
                millisecondsSinceEpoch: now.millisecondsSinceEpoch + Int64(seconds * 1000)
            )
        }
        return AuthToken(accessToken: access, refreshToken: refresh ?? previous, expiresAt: expiresAt)
    }
}
