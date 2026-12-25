import Foundation

/// A vendor-independent push notification.
public struct NotificationPayload: Sendable, Equatable {
    public let title: String?
    public let body: String?
    /// Custom keys. Values that were not strings are their JSON text.
    public let data: [String: String]

    public init(title: String? = nil, body: String? = nil, data: [String: String] = [:]) {
        self.title = title
        self.body = body
        self.data = data
    }

    /// The first non-empty of `data["route"]`, `data["deeplink"]` and `data["url"]`.
    public var route: String? {
        ["route", "deeplink", "url"].lazy.compactMap { data[$0] }.first { !$0.isEmpty }
    }

    /// Parses an APNs `userInfo`, an FCM `{notification, data}` map or a flat map.
    /// Malformed input gives a payload with whatever could be read.
    public static func parse(_ raw: [AnyHashable: Any]) -> NotificationPayload {
        let map = stringKeyed(raw)
        if let aps = map["aps"] {
            let alert = (aps as? [AnyHashable: Any]).map(stringKeyed)?["alert"]
            let fields = (alert as? [AnyHashable: Any]).map(stringKeyed)
            return NotificationPayload(
                title: fields?["title"] as? String,
                body: fields?["body"] as? String ?? alert as? String,
                data: strings(map.filter { $0.key != "aps" })
            )
        }
        let notification = (map["notification"] as? [AnyHashable: Any]).map(stringKeyed)
        let data = (map["data"] as? [AnyHashable: Any]).map(stringKeyed)
        if notification != nil || data != nil {
            return NotificationPayload(
                title: notification?["title"] as? String,
                body: notification?["body"] as? String,
                data: strings(data ?? [:])
            )
        }
        return NotificationPayload(
            title: map["title"] as? String,
            body: map["body"] as? String,
            data: strings(map.filter { $0.key != "title" && $0.key != "body" })
        )
    }

    private static func stringKeyed(_ map: [AnyHashable: Any]) -> [String: Any] {
        map.reduce(into: [:]) { result, pair in
            if let key = pair.key.base as? String { result[key] = pair.value }
        }
    }

    private static func strings(_ map: [String: Any]) -> [String: String] {
        map.mapValues(text)
    }

    private static func text(_ value: Any) -> String {
        if let string = value as? String { return string }
        if value is NSNull { return "null" }
        if let number = value as? NSNumber {
            if ConfigValue.isBool(number) { return number.boolValue ? "true" : "false" }
            return number.stringValue
        }
        // `isValidJSONObject` first: JSONSerialization raises an exception on anything else.
        let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
        if JSONSerialization.isValidJSONObject(value),
           let json = try? JSONSerialization.data(withJSONObject: value, options: options) {
            return String(decoding: json, as: UTF8.self)
        }
        return String(describing: value)
    }
}
