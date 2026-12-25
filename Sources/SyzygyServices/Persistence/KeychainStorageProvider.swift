import Foundation
import Security
import SyzygyFoundation

// MARK: - KeychainAccessibility

/// When Keychain items can be read.
public enum KeychainAccessibility: Sendable {
    /// After the first unlock since boot; not migrated to other devices (default).
    case afterFirstUnlockThisDeviceOnly
    /// After the first unlock since boot.
    case afterFirstUnlock
    /// Only while unlocked; not migrated to other devices.
    case whenUnlockedThisDeviceOnly
    /// Only while unlocked.
    case whenUnlocked
    /// Only while unlocked and a passcode is set; not migrated to other devices.
    case whenPasscodeSetThisDeviceOnly

    var attribute: CFString {
        switch self {
        case .afterFirstUnlockThisDeviceOnly: return kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        case .afterFirstUnlock: return kSecAttrAccessibleAfterFirstUnlock
        case .whenUnlockedThisDeviceOnly: return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        case .whenUnlocked: return kSecAttrAccessibleWhenUnlocked
        case .whenPasscodeSetThisDeviceOnly: return kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
        }
    }
}

// MARK: - KeychainStorageProvider

/// A `SyzygyFoundation.StorageProvider` backed by the system Keychain for sensitive data.
///
/// Failed reads, writes and deletes throw `StorageServiceError`. `clear()` removes only the items of
/// this provider's `service`, and keeps the device ID.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public final class KeychainStorageProvider: SyzygyFoundation.StorageProvider, @unchecked Sendable {

    private let service: String
    private let accessibility: KeychainAccessibility
    private let lock = NSLock()

    /// Initialises the provider.
    /// - Parameters:
    ///   - service: The Keychain service name used to namespace entries.
    ///   - accessibility: Applied to every item written.
    public init(
        service: String = Bundle.main.bundleIdentifier ?? "com.syzygy.services",
        accessibility: KeychainAccessibility = .afterFirstUnlockThisDeviceOnly
    ) {
        self.service = service
        self.accessibility = accessibility
    }

    public func get<T: Codable & Sendable>(_ key: StorageKey<T>) async throws -> T? {
        guard let data = try read(key.identifier) else { return key.defaultValue }
        return try StorageCodec.decode(data, key: key.identifier)
    }

    public func set<T: Codable & Sendable>(_ value: T, for key: StorageKey<T>) async throws {
        try write(StorageCodec.encode(value), account: key.identifier)
    }

    public func remove<T: Codable & Sendable>(_ key: StorageKey<T>) async throws {
        try delete(key.identifier)
    }

    public func clear() async throws {
        for account in try accounts() where account != PlatformDeviceProvider.deviceIdentifierKey {
            try delete(account)
        }
    }

    // MARK: - Synchronous access (Keychain calls are synchronous)

    func read(_ account: String) throws -> Data? {
        try lock.withLock {
            var query = itemQuery(account)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess else { throw failure("read", status) }
            return result as? Data
        }
    }

    func write(_ data: Data, account: String) throws {
        try lock.withLock {
            let query = itemQuery(account)
            let attributes: [String: Any] = [
                kSecValueData as String: data,
                kSecAttrAccessible as String: accessibility.attribute
            ]
            var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw failure("write", status) }
        }
    }

    func delete(_ account: String) throws {
        try lock.withLock {
            let status = SecItemDelete(itemQuery(account) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw failure("delete", status)
            }
        }
    }

    private func accounts() throws -> [String] {
        try lock.withLock {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitAll
            ]
            var result: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecItemNotFound { return [] }
            guard status == errSecSuccess else { throw failure("list", status) }
            let items = result as? [[String: Any]] ?? []
            return items.compactMap { $0[kSecAttrAccount as String] as? String }
        }
    }

    private func itemQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private func failure(_ operation: String, _ status: OSStatus) -> StorageServiceError {
        StorageServiceError(
            code: SyzygyErrorCode(rawValue: "storage_failed"),
            message: "Keychain \(operation) failed (OSStatus \(status))"
        )
    }
}
