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
        "email", "userid", "uid", "traits", "sessionid",
        "passwd", "pwd", "passcode", "pin", "otp", "apisecret", "apitoken", "authtoken",
        "sessiontoken", "bearertoken", "privatetoken", "privatekey", "secretkey", "secretaccesskey",
        "accesskey", "csrftoken", "xcsrftoken", "xauthtoken", "devicetoken", "pushtoken", "fcmtoken",
        "codeverifier", "clientassertion", "assertion", "xgoogapikey", "subscriptionkey",
        "ocpapimsubscriptionkey", "signature", "xamzsignature", "xamzsecuritytoken",
        "xamzcredential", "cardnumber", "creditcard", "cvv", "cvc", "ssn"
    ]

    /// Too common to hide everywhere, so only hidden as URL query and fragment parameters.
    private static let sensitiveParameters: Set<String> = ["key", "sig"]

    package static func isSensitive(_ key: String) -> Bool {
        sensitiveKeys.contains(normalize(key))
    }

    private static func normalize(_ key: String) -> String {
        let decoded = key.removingPercentEncoding ?? key
        return decoded.lowercased().filter { $0 != "-" && $0 != "_" }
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
        if let fragment { result += "#" + redactFragment(fragment) }
        return result
    }

    /// Applies `redactURL` to every URL found inside free text.
    ///
    /// A URL is a scheme (a letter, then letters, digits, `+`, `.` or `-`), `://`, and everything up to
    /// white space or one of `"'<>,}]`. It is found by one pass over the text, not by a regular
    /// expression, so that long input takes linear time.
    package static func redactText(_ text: String) -> String {
        let scalars = text.unicodeScalars
        let end = scalars.endIndex
        var result = String.UnicodeScalarView()
        var copied = scalars.startIndex
        var index = scalars.startIndex
        while index < end {
            guard scalars[index] == ":", let body = indexAfterSeparator(in: scalars, at: index) else {
                scalars.formIndex(after: &index)
                continue
            }
            var start: String.Index?
            var back = index
            while back > copied {
                let previous = scalars.index(before: back)
                guard isSchemeScalar(scalars[previous]) else { break }
                if isLetter(scalars[previous]) { start = previous }
                back = previous
            }
            var stop = body
            while stop < end, isURLScalar(scalars[stop]) { scalars.formIndex(after: &stop) }
            guard let start, stop > body else {
                scalars.formIndex(after: &index)
                continue
            }
            result.append(contentsOf: scalars[copied..<start])
            result.append(contentsOf: redactURL(String(String.UnicodeScalarView(scalars[start..<stop]))).unicodeScalars)
            copied = stop
            index = stop
        }
        guard copied > scalars.startIndex else { return text }
        result.append(contentsOf: scalars[copied...])
        return String(result)
    }

    /// The index after `://` when it starts at `colon`.
    private static func indexAfterSeparator(
        in scalars: String.UnicodeScalarView, at colon: String.Index
    ) -> String.Index? {
        var index = scalars.index(after: colon)
        for _ in 0..<2 {
            guard index < scalars.endIndex, scalars[index] == "/" else { return nil }
            scalars.formIndex(after: &index)
        }
        return index
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    private static func isSchemeScalar(_ scalar: Unicode.Scalar) -> Bool {
        isLetter(scalar) || ("0"..."9").contains(scalar) || scalar == "+" || scalar == "." || scalar == "-"
    }

    private static func isURLScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "\"", "'", "<", ">", ",", "}", "]": return false
        default: return !scalar.properties.isWhitespace
        }
    }

    private static func redactUserInfo(_ base: String) -> String {
        guard let scheme = base.range(of: "://") else { return base }
        let authority = base[scheme.upperBound...].prefix { $0 != "/" }
        guard let at = authority.lastIndex(of: "@") else { return base }
        var result = base
        result.replaceSubrange(scheme.upperBound..<at, with: placeholder)
        return result
    }

    /// As `redactPairs`, also reading parameters after a `?`, as in `#/callback?token=x`. A hidden
    /// value still runs to the next `&`.
    private static func redactFragment(_ fragment: Substring) -> String {
        fragment.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            for part in pair.split(separator: "?", omittingEmptySubsequences: false) {
                guard let equals = part.firstIndex(of: "=") else { continue }
                if isSensitiveParameter(String(part[..<equals])) {
                    return "\(pair[..<part.startIndex])\(part[..<equals])=\(placeholder)"
                }
            }
            return String(pair)
        }.joined(separator: "&")
    }

    private static func isSensitiveParameter(_ key: String) -> Bool {
        isSensitive(key) || sensitiveParameters.contains(normalize(key))
    }

    private static func redactPairs(_ pairs: Substring) -> String {
        pairs.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            guard let equals = pair.firstIndex(of: "=") else { return String(pair) }
            let key = String(pair[..<equals])
            return isSensitiveParameter(key) ? "\(key)=\(placeholder)" : String(pair)
        }.joined(separator: "&")
    }
}
