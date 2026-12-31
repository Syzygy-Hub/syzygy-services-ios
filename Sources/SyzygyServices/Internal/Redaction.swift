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

    /// Too common to hide everywhere, so only hidden as URL query parameters.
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

    /// Redacts the userinfo, sensitive query values and the whole fragment of a single URL.
    ///
    /// Works on Unicode scalars, so a combining mark cannot hide a `#`, `?`, `@` or `=`.
    package static func redactURL(_ url: String) -> String {
        var rest = url.unicodeScalars[...]
        var fragment: Substring.UnicodeScalarView?
        var query: Substring.UnicodeScalarView?
        if let hash = rest.firstIndex(of: "#") {
            fragment = rest[rest.index(after: hash)...]
            rest = rest[..<hash]
        }
        if let mark = rest.firstIndex(of: "?") {
            query = rest[rest.index(after: mark)...]
            rest = rest[..<mark]
        }
        var result = redactUserInfo(rest)
        if let query { result += "?" + redactQuery(query) }
        if let fragment { result += fragment.isEmpty ? "#" : "#" + placeholder }
        return result
    }

    /// Redacts any logged string.
    ///
    /// Text that starts with a URL, after any white space, is first redacted as one URL, so a space or quote
    /// inside a secret does not cut it short. URLs later in the text are then redacted too.
    package static func redactText(_ text: String) -> String {
        let scalars = text.unicodeScalars
        let start = scalars.firstIndex { !$0.properties.isWhitespace } ?? scalars.endIndex
        guard startsWithScheme(scalars[start...]) else { return redactURLs(in: text) }
        return redactURLs(in: string(scalars[..<start]) + redactURL(string(scalars[start...])))
    }

    /// Whether the text starts with a scheme and `://`.
    private static func startsWithScheme(_ text: Substring.UnicodeScalarView) -> Bool {
        guard let first = text.first, isLetter(first) else { return false }
        return text.drop(while: isSchemeScalar).starts(with: "://".unicodeScalars)
    }

    /// Applies `redactURL` to every URL found inside free text.
    ///
    /// A URL is a scheme (a letter, then letters, digits, `+`, `.` or `-`), `://`, and everything up to
    /// white space or one of `"'<>` (an existing `<redacted>` belongs to the URL). It is found by one pass over the text, not by a regular
    /// expression, so that long input takes linear time.
    private static func redactURLs(in text: String) -> String {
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
            while stop < end {
                if isURLScalar(scalars[stop]) {
                    scalars.formIndex(after: &stop)
                } else if scalars[stop...].starts(with: placeholder.unicodeScalars) {
                    stop = scalars.index(stop, offsetBy: placeholder.unicodeScalars.count)
                } else {
                    break
                }
            }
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
        case "\"", "'", "<", ">": return false
        default: return !scalar.properties.isWhitespace
        }
    }

    /// Hides everything before the last `@` of the authority, which runs from `://` to the first `/`.
    private static func redactUserInfo(_ base: Substring.UnicodeScalarView) -> String {
        var index = base.startIndex
        while index < base.endIndex {
            if base[index] == ":", base[index...].dropFirst().starts(with: "//".unicodeScalars) {
                let start = base.index(index, offsetBy: 3)
                let authority = base[start...].prefix { $0 != "/" }
                guard let at = authority.lastIndex(of: "@") else { break }
                return string(base[..<start]) + placeholder + string(base[at...])
            }
            base.formIndex(after: &index)
        }
        return string(base)
    }

    /// A name starts after `?`, `&` or `;`, and a hidden value runs to the next `&`.
    private static func redactQuery(_ query: Substring.UnicodeScalarView) -> String {
        query.split(separator: "&", omittingEmptySubsequences: false).map { pair -> String in
            for part in pair.split(omittingEmptySubsequences: false, whereSeparator: { $0 == ";" || $0 == "?" }) {
                guard let equals = part.firstIndex(of: "=") else { continue }
                if isSensitiveParameter(string(part[..<equals])) {
                    return string(pair[...equals]) + placeholder
                }
            }
            return string(pair)
        }.joined(separator: "&")
    }

    private static func isSensitiveParameter(_ name: String) -> Bool {
        isSensitive(name) || sensitiveParameters.contains(normalize(name))
    }

    private static func string(_ scalars: Substring.UnicodeScalarView) -> String {
        String(String.UnicodeScalarView(scalars))
    }
}
