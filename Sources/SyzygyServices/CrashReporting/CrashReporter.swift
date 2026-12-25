import Foundation
import SyzygyFoundation

// MARK: - Breadcrumb

/// A single navigation/event breadcrumb for crash context.
public struct Breadcrumb: Sendable {
    /// A human-readable message describing the breadcrumb event.
    public let message: String
    /// Optional key-value metadata attached to the breadcrumb.
    public let metadata: [String: String]
    /// When the breadcrumb was recorded.
    public let timestamp: Date

    public init(message: String, metadata: [String: String] = [:], timestamp: Date = Date()) {
        self.message = message
        self.metadata = metadata
        self.timestamp = timestamp
    }
}

// MARK: - CrashReporter Protocol

/// Defines the contract for crash and non-fatal error reporting.
public protocol CrashReporter: Sendable {
    /// Records a non-fatal error with optional metadata.
    func recordError(_ error: any Error, metadata: [String: String])
    /// Logs a fatal crash (stub — does not terminate the process).
    func reportCrash(message: String, metadata: [String: String])
    /// Sets identifying context for the current user.
    func setUserContext(userId: String, email: String?)
    /// Stores a custom key-value pair for context in crash reports.
    func setMetadata(key: String, value: String)
    /// Leaves a breadcrumb for crash context. Stored in a circular buffer (last 20 kept).
    func leaveBreadcrumb(message: String, metadata: [String: String]?)
    /// Clears all stored breadcrumbs.
    func clearBreadcrumbs()
}
