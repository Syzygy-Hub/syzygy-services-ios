import Foundation
import SyzygyFoundation
import SyzygyServices

/// A `SyzygyFoundation.AnalyticsProvider` that prints events to the console, for development
/// and tests. Sensitive values are redacted and nothing is printed in release builds.
public final class ConsoleAnalyticsProvider: SyzygyFoundation.AnalyticsProvider, @unchecked Sendable {

    private let lock = NSLock()
    private var userProperties: [String: AnalyticsValue] = [:]
    private var _sessionId = SyzygyID<ConsoleAnalyticsProvider>.generate().rawValue
    private var _lastTrackedProperties: [String: AnalyticsValue]?

    /// The current session identifier.
    public var sessionId: String {
        lock.withLock { _sessionId }
    }

    /// Output sink — defaults to `print`. Override in tests to capture log lines.
    var logger: (String) -> Void = { print($0) }

    public init() {}

    public func track(_ event: AnalyticsEvent) {
        let enriched = lock.withLock { () -> [String: AnalyticsValue] in
            var properties = event.properties
            properties["session_id"] = .string(_sessionId)
            // As the React Native double: the app's properties redacted, the session ID added after.
            var recorded = Redaction.redactValues(event.properties)
            recorded["session_id"] = .string(_sessionId)
            _lastTrackedProperties = recorded
            return properties
        }
        let redacted = Redaction.redactValues(enriched)
        log("[Analytics] event=\(Redaction.redactText(event.name)) properties=\(redacted) ts=\(event.timestamp.millisecondsSinceEpoch)")
    }

    /// The properties of the most recently tracked event, redacted, with its `session_id`.
    public func lastTrackedProperties() -> [String: AnalyticsValue]? {
        lock.withLock { _lastTrackedProperties }
    }

    public func identify(userId: String, traits: [String: AnalyticsValue]) {
        lock.withLock {
            userProperties["userId"] = .string(userId)
            traits.forEach { userProperties[$0.key] = $0.value }
        }
        let redactedUserId = Redaction.redact(key: "userId", value: userId)
        log("[Analytics] identify userId=\(redactedUserId) traits=\(Redaction.redactValues(traits))")
    }

    public func reset() {
        lock.withLock {
            userProperties.removeAll()
            _sessionId = SyzygyID<ConsoleAnalyticsProvider>.generate().rawValue
        }
        log("[Analytics] reset")
    }

    /// Tracks a `screen_view` event with the given screen name.
    public func trackScreen(_ name: String, properties: [String: AnalyticsValue] = [:]) {
        var props = properties
        props["screen_name"] = .string(name)
        track(AnalyticsEvent(name: "screen_view", properties: props))
    }

    /// The current in-memory user properties.
    public func currentUserProperties() -> [String: AnalyticsValue] {
        lock.withLock { userProperties }
    }

    private func log(_ line: @autoclosure () -> String) {
#if DEBUG
        logger(line())
#endif
    }
}
