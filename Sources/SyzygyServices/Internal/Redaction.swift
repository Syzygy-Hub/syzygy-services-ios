import Foundation
import SyzygyFoundation

/// The one redaction list and helper used for everything this package logs.
/// Visible to the testing target, not to apps.
package enum Redaction {

    package static let placeholder = "<redacted>"

    /// Compared case-insensitively, ignoring `-` and `_`.
    private static let sensitiveKeys: Set<String> = [
        "authorization", "proxyauthorization", "cookie", "setcookie", "xapikey", "apikey",
        "token", "accesstoken", "refreshtoken", "idtoken", "password", "secret", "clientsecret",
        "email", "userid", "uid", "traits", "sessionid"
    ]

    package static func isSensitive(_ key: String) -> Bool {
        let decoded = key.removingPercentEncoding ?? key
        let normalized = decoded.lowercased().filter { $0 != "-" && $0 != "_" }
        return sensitiveKeys.contains(normalized)
    }

    /// Redacts the value of a sensitive key. Other values have any URL inside them redacted.
    package static func redact(key: String, value: String) -> String {
        isSensitive(key) ? placeholder : redactText(value)
    }

    /// Headers, crash metadata and breadcrumb metadata.
    package static func redactMap(_ map: [String: String]) -> [String: String] {
        map.reduce(into: [:]) { $0[$1.key] = redact(key: $1.key, value: $1.value) }
    }

    /// Analytics properties, including nested objects and lists.
    package static func redactValues(_ map: [String: AnalyticsValue]) -> [String: AnalyticsValue] {
        map.reduce(into: [:]) { result, pair in
            result[pair.key] = isSensitive(pair.key) ? .string(placeholder) : redactValue(pair.value)
        }
    }

    private static func redactValue(_ value: AnalyticsValue) -> AnalyticsValue {
        switch value {
        case .string(let text): return .string(redactText(text))
        case .list(let items): return .list(items.map(redactValue))
        case .object(let map): return .object(redactValues(map))
        default: return value
        }
    }

    /// Redacts userinfo, and sensitive query and fragment values, of a single URL.
    package static func redactURL(_ url: String) -> String {
        var rest = Substring(url)
        var fragment: Substring?
        var query: Substring?
        if let hash = rest.firstIndex(of: "#") {
            fragment = rest[rest.index(after: hash)...]
            rest = rest[..<hash]
        }
        if let mark = rest.firstIndex(of: "?") {
            query = rest[rest.index(after: mark)...]
            rest = rest[..<mark]
        }
        var result = redactUserInfo(String(rest))
        if let query { result += "?" + redactPairs(query) }
        if let fragment { result += "#" + redactPairs(fragment) }
        return result
    }

    /// Applies `redactURL` to every URL found inside free text.
    package static func redactText(_ text: String) -> String {
        guard text.contains("://"),
              let regex = try? NSRegularExpression(pattern: "[A-Za-z][A-Za-z0-9+.-]*://[^\\s\"'<>,}\\]]+")
        else { return text }
        var result = text
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches.reversed() {
            guard let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: redactURL(String(result[range])))
        }
        return result
    }

    private static func redactUserInfo(_ base: String) -> String {
        guard let scheme = base.range(of: "://") else { return base }
        let authority = base[scheme.upperBound...].prefix { $0 != "/" }
        guard let at = authority.lastIndex(of: "@") else { return base }
        var result = base
        result.replaceSubrange(scheme.upperBound..<at, with: placeholder)
        return result
    }

    private static func redactPairs(_ pairs: Substring) -> String {
        pairs.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            guard let equals = pair.firstIndex(of: "=") else { return String(pair) }
            let key = String(pair[..<equals])
            return isSensitive(key) ? "\(key)=\(placeholder)" : String(pair)
        }.joined(separator: "&")
    }
}
