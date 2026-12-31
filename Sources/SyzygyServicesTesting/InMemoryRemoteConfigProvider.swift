import Foundation
import SyzygyFoundation
import SyzygyServices

// MARK: - InMemoryRemoteConfigProvider

/// An in-memory `RemoteConfigProvider` useful for testing and previews.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public final class InMemoryRemoteConfigProvider: RemoteConfigProvider, @unchecked Sendable {

    private let lock = NSLock()
    private var store: [String: Any]
    private var _lastFetchDate: Date?

    private let timeProvider: any TimeProvider

    /// Initialises the provider with an optional initial store.
    public convenience init(initialValues: [String: Any] = [:]) {
        self.init(initialValues: initialValues, timeProvider: SystemTimeProvider())
    }

    /// As above, taking `lastFetchDate` from `timeProvider`.
    public init(initialValues: [String: Any] = [:], timeProvider: any TimeProvider) {
        self.store = initialValues
        self.timeProvider = timeProvider
    }

    public func fetch() async {
        let now = Double(timeProvider.now().millisecondsSinceEpoch) / 1000
        lock.withLock { _lastFetchDate = Date(timeIntervalSince1970: now) }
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
