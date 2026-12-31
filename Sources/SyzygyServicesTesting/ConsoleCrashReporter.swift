import Foundation
import SyzygyFoundation
import SyzygyServices

// MARK: - ConsoleCrashReporter

/// A `CrashReporter` that prints to the console and keeps context in memory, for development
/// and tests. Sensitive values are redacted.
public final class ConsoleCrashReporter: CrashReporter, @unchecked Sendable {

    private static let maxBreadcrumbs = 20

    private let lock = NSLock()
    private var metadata: [String: String] = [:]
    private var userContext: (userId: String, email: String?)?
    /// Circular buffer of the most recent breadcrumbs (capped at `maxBreadcrumbs`).
    private var breadcrumbs: [Breadcrumb] = []

    /// Output sink — defaults to `print`. Override in tests to capture log lines.
    var logger: (String) -> Void = { print($0) }

    private let timeProvider: any TimeProvider

    /// Initialises the reporter.
    public convenience init() {
        self.init(timeProvider: SystemTimeProvider())
    }

    /// Initialises the reporter, stamping breadcrumbs with `timeProvider`.
    public init(timeProvider: any TimeProvider) {
        self.timeProvider = timeProvider
    }

    public func recordError(_ error: any Error, metadata extra: [String: String]) {
        let ctx = lock.withLock { mergedContext(with: extra) }
        let safeError = Redaction.redactText("\(error)")
        logger("[CrashReporter] NON-FATAL error=\(safeError) context=\(Redaction.redactMap(ctx))")
    }

    public func reportCrash(message: String, metadata extra: [String: String]) {
        let (ctx, crumbs) = lock.withLock { (mergedContext(with: extra), breadcrumbs) }
        let crumbsDescription = crumbs.map {
            "[\(Redaction.redactText($0.message)) \(Redaction.redactMap($0.metadata))]"
        }.joined(separator: ", ")
        let redacted = Redaction.redactMap(ctx)
        let safeMessage = Redaction.redactText(message)
        logger("[CrashReporter] CRASH message=\(safeMessage) context=\(redacted) breadcrumbs=[\(crumbsDescription)]")
        // Stub: in production this would forward to a crash-reporting SDK.
    }

    public func setUserContext(userId: String, email: String?) {
        lock.withLock {
            userContext = (userId: userId, email: email)
        }
        let redactedUserId = Redaction.redact(key: "userId", value: userId)
        let redactedEmail = email.map { Redaction.redact(key: "email", value: $0) } ?? "nil"
        logger("[CrashReporter] setUserContext userId=\(redactedUserId) email=\(redactedEmail)")
    }

    public func setMetadata(key: String, value: String) {
        lock.withLock { metadata[key] = value }
        logger("[CrashReporter] setMetadata \(key)=\(Redaction.redact(key: key, value: value))")
    }

    public func leaveBreadcrumb(message: String, metadata: [String: String]? = nil) {
        lock.withLock {
            if breadcrumbs.count >= ConsoleCrashReporter.maxBreadcrumbs {
                breadcrumbs.removeFirst()
            }
            breadcrumbs.append(Breadcrumb(
                message: Redaction.redactText(message), metadata: Redaction.redactMap(metadata ?? [:]),
                timestamp: Date(timeIntervalSince1970: Double(timeProvider.now().millisecondsSinceEpoch) / 1000)
            ))
        }
        let safeMetadata = Redaction.redactMap(metadata ?? [:])
        logger("[CrashReporter] breadcrumb=\(Redaction.redactText(message)) metadata=\(safeMetadata)")
    }

    public func clearBreadcrumbs() {
        lock.withLock { breadcrumbs.removeAll() }
        logger("[CrashReporter] clearBreadcrumbs")
    }

    /// Returns a snapshot of the stored metadata, redacted (for testing).
    public func currentMetadata() -> [String: String] {
        lock.withLock { Redaction.redactMap(metadata) }
    }

    /// Returns the stored user context, if any (for testing).
    public func currentUserContext() -> (userId: String, email: String?)? {
        lock.withLock { userContext }
    }

    /// Returns the current breadcrumb buffer, redacted (for testing).
    public func currentBreadcrumbs() -> [Breadcrumb] {
        lock.withLock { breadcrumbs }
    }

    // MARK: - Private

    private func mergedContext(with extra: [String: String]) -> [String: String] {
        var ctx = metadata
        extra.forEach { ctx[$0.key] = $0.value }
        if let user = userContext {
            ctx["userId"] = user.userId
            if let email = user.email { ctx["email"] = email }
        }
        return ctx
    }
}
