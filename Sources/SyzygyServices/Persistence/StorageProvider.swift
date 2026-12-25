import Foundation
import SyzygyFoundation

// MARK: - StorageServiceError

/// A storage-layer error conforming to `SyzygyError`.
public struct StorageServiceError: SyzygyError {
    public let code: SyzygyErrorCode
    public let message: String
    public let severity: SyzygyErrorSeverity
    public let underlyingError: (any Error)?

    public init(
        code: SyzygyErrorCode = .decodingFailed,
        message: String,
        severity: SyzygyErrorSeverity = .error,
        underlyingError: (any Error)? = nil
    ) {
        self.code = code
        self.message = message
        self.severity = severity
        self.underlyingError = underlyingError
    }
}

/// JSON coding shared by the storage providers.
enum StorageCodec {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try JSONEncoder().encode(value)
        } catch {
            throw SyzygyStorageError.encodingFailed(underlying: error)
        }
    }

    /// Throws `SyzygyStorageError.decodingFailed`; its underlying `StorageServiceError` names the
    /// key, the stored type and the requested type, but never the stored value.
    static func decode<T: Decodable>(_ data: Data, key: String) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            let stored = (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed))
                .map { String(describing: Swift.type(of: $0)) } ?? "unknown"
            throw SyzygyStorageError.decodingFailed(underlying: StorageServiceError(
                message: "Type mismatch for key '\(key)': stored type is \(stored), requested type is \(T.self)"
            ))
        }
    }
}

// MARK: - UserDefaultsStorageProvider

/// A `SyzygyFoundation.StorageProvider` backed by `UserDefaults` for non-sensitive data.
///
/// `clear()` removes only the keys written through this class, never other app data.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public final class UserDefaultsStorageProvider: SyzygyFoundation.StorageProvider, @unchecked Sendable {

    /// Defaults key holding the list of keys this provider has written.
    private static let indexKey = "com.syzygy.storage.keys"

    private let defaults: UserDefaults
    private let lock = NSLock()

    /// Initialises the provider with a `UserDefaults` suite.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func get<T: Codable & Sendable>(_ key: StorageKey<T>) async throws -> T? {
        let stored = lock.withLock { defaults.object(forKey: key.identifier) }
        guard let stored else { return key.defaultValue }
        return try StorageCodec.decode(stored as? Data ?? Data(), key: key.identifier)
    }

    public func set<T: Codable & Sendable>(_ value: T, for key: StorageKey<T>) async throws {
        let data = try StorageCodec.encode(value)
        lock.withLock {
            defaults.set(data, forKey: key.identifier)
            var index = writtenKeys()
            index.insert(key.identifier)
            defaults.set(index.sorted(), forKey: Self.indexKey)
        }
    }

    public func remove<T: Codable & Sendable>(_ key: StorageKey<T>) async throws {
        lock.withLock {
            defaults.removeObject(forKey: key.identifier)
            var index = writtenKeys()
            index.remove(key.identifier)
            defaults.set(index.sorted(), forKey: Self.indexKey)
        }
    }

    public func clear() async throws {
        lock.withLock {
            for key in writtenKeys() where key != PlatformDeviceProvider.deviceIdentifierKey {
                defaults.removeObject(forKey: key)
            }
            defaults.removeObject(forKey: Self.indexKey)
        }
    }

    private func writtenKeys() -> Set<String> {
        Set(defaults.stringArray(forKey: Self.indexKey) ?? [])
    }
}
