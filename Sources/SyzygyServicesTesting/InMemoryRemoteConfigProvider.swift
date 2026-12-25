import Foundation
import SyzygyServices

// MARK: - InMemoryRemoteConfigProvider

/// An in-memory `RemoteConfigProvider` useful for testing and previews.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public final class InMemoryRemoteConfigProvider: RemoteConfigProvider, @unchecked Sendable {

    private let lock = NSLock()
    private var store: [String: Any]
    private var _lastFetchDate: Date?

    /// Initialises the provider with an optional initial store.
    public init(initialValues: [String: Any] = [:]) {
        self.store = initialValues
    }

    public func fetch() async {
        lock.withLock { _lastFetchDate = Date() }
    }

    public func string(forKey key: String) -> String? {
        lock.withLock { ConfigValue.string(store[key]) }
    }

    public func int(forKey key: String) -> Int? {
        lock.withLock { ConfigValue.int(store[key]) }
    }

    public func bool(forKey key: String) -> Bool? {
        lock.withLock { ConfigValue.bool(store[key]) }
    }

    public func double(forKey key: String) -> Double? {
        lock.withLock { ConfigValue.double(store[key]) }
    }

    public var lastFetchDate: Date? {
        lock.withLock { _lastFetchDate }
    }

    /// Sets a value directly (for testing).
    public func setValue(_ value: Any?, forKey key: String) {
        lock.withLock { store[key] = value }
    }
}
