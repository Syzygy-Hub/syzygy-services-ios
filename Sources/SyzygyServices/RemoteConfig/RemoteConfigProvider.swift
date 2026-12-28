import Foundation
import SyzygyFoundation

// MARK: - RemoteConfigProvider Protocol

/// Defines the contract for fetching and reading remote configuration values.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public protocol RemoteConfigProvider: Sendable {
    /// Fetches the remote configuration. Falls back to defaults on failure.
    func fetch() async
    /// Returns the typed `String` value for `key`, or `nil`.
    func string(forKey key: String) -> String?
    /// Returns the typed `Int` value for `key`, or `nil`.
    func int(forKey key: String) -> Int?
    /// Returns the typed `Bool` value for `key`, or `nil`.
    func bool(forKey key: String) -> Bool?
    /// Returns the typed `Double` value for `key`, or `nil`.
    func double(forKey key: String) -> Double?
    /// The timestamp of the most recent successful fetch, or `nil` if never fetched.
    var lastFetchDate: Date? { get }
}

// MARK: - NetworkedRemoteConfigProvider

/// A `RemoteConfigProvider` that fetches config from a remote endpoint via a `NetworkClientProtocol`.
/// A failed fetch, a non-2xx response or a body that is not a JSON object keeps the previous values
/// and leaves `lastFetchDate` unchanged.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public final class NetworkedRemoteConfigProvider: RemoteConfigProvider, @unchecked Sendable {

    private let client: any NetworkClientProtocol
    private let endpoint: String
    private var defaults: [String: Any]
    /// The cache time-to-live in seconds. A cached response is returned without a network
    /// request while `Date() - lastFetchDate < cacheTtlSeconds`.
    public let cacheTtlSeconds: TimeInterval

    private let lock = NSLock()
    private var store: [String: Any]
    private var _lastFetchDate: Date?
    private let timeProvider: any TimeProvider

    /// Initialises the provider.
    /// - Parameters:
    ///   - client: The network client used to fetch remote config.
    ///   - endpoint: The URL string of the remote config endpoint.
    ///   - defaults: Default values returned when a key is not present in the fetched config.
    ///   - cacheTtlSeconds: How long (in seconds) a successful fetch result is considered fresh
    ///     before the next `fetch()` call hits the network again. Defaults to 3600 (one hour).
    public convenience init(
        client: any NetworkClientProtocol,
        endpoint: String,
        defaults: [String: Any] = [:],
        cacheTtlSeconds: TimeInterval = 3600
    ) {
        self.init(
            client: client, endpoint: endpoint, defaults: defaults,
            cacheTtlSeconds: cacheTtlSeconds, timeProvider: SystemTimeProvider()
        )
    }

    /// As above, reading the age of the cached values from `timeProvider`.
    public init(
        client: any NetworkClientProtocol,
        endpoint: String,
        defaults: [String: Any] = [:],
        cacheTtlSeconds: TimeInterval = 3600,
        timeProvider: any TimeProvider
    ) {
        self.timeProvider = timeProvider
        self.client = client
        self.endpoint = endpoint
        self.defaults = defaults
        self.cacheTtlSeconds = cacheTtlSeconds
        self.store = defaults
    }

    /// Fetches the remote configuration, respecting the cache TTL.
    ///
    /// If a successful fetch occurred within `cacheTtlSeconds`, this method returns
    /// immediately without making a network request. Otherwise it fetches from the
    /// configured endpoint and updates both the in-memory store and `lastFetchDate`.
    public func fetch() async {
        // Return cached result if still within TTL
        let isFresh = lock.withLock { () -> Bool in
            guard let last = _lastFetchDate else { return false }
            return timeProvider.date().timeIntervalSince(last) < cacheTtlSeconds
        }
        guard !isFresh else { return }

        let request = NetworkRequest(url: endpoint, method: .get)
        do {
            let response = try await client.execute(request)
            guard response.isSuccess,
                  let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any] else {
                return
            }
            lock.withLock {
                // Exactly the defaults plus this response; a JSON null leaves the default.
                store = defaults.merging(json.filter { !($0.value is NSNull) }) { $1 }
                _lastFetchDate = timeProvider.date()
            }
        } catch {
            // Network failure — silently retain existing store (defaults)
        }
    }

    public func string(forKey key: String) -> String? {
        lock.withLock { ConfigValue.string(store[key]) }
    }

    /// Whole numbers only; strings are not converted.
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
}

// MARK: - ConfigValue

/// Typed reads of parsed JSON values. `NSNumber` bridges booleans to numbers, so check the type.
package enum ConfigValue {
    package static func isBool(_ value: NSNumber) -> Bool {
        CFGetTypeID(value) == CFBooleanGetTypeID()
    }

    package static func string(_ value: Any?) -> String? {
        value as? String
    }

    package static func bool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, isBool(number) else { return nil }
        return number.boolValue
    }

    package static func int(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, !isBool(number) else { return nil }
        return number as? Int
    }

    package static func double(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, !isBool(number) else { return nil }
        return number.doubleValue
    }
}
