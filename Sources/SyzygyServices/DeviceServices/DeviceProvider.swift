import Foundation
import SyzygyFoundation
#if canImport(UIKit)
import UIKit
#endif

// MARK: - DeviceProvider Protocol

/// Defines the contract for accessing device information.
public protocol DeviceProvider: Sendable {
    /// A persistent unique identifier for this device/installation (stored in Keychain).
    var deviceId: String { get }
    /// The platform name — always `"ios"` on iOS targets.
    var platform: String { get }
    /// The OS version string (e.g. `"17.2"`).
    var osVersion: String { get }
    /// The marketing version of the app (e.g. `"1.0.0"`), or `"unknown"` if unavailable.
    var appVersion: String { get }
    /// `true` when running inside the Xcode Simulator.
    var isSimulator: Bool { get }
}

// MARK: - PlatformDeviceProvider

#if canImport(UIKit)
/// `UIDevice` belongs to the main actor. From another thread this waits for the main thread.
private func onMain<Value: Sendable>(_ read: @MainActor () -> Value) -> Value {
    if Thread.isMainThread { return MainActor.assumeIsolated(read) }
    return DispatchQueue.main.sync { MainActor.assumeIsolated(read) }
}
#endif

/// A `DeviceProvider` backed by platform APIs.
///
/// `model`, `systemName` and `identifierForVendor` are read on the main thread. Do not read them on
/// another thread while the main thread waits for it.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public final class PlatformDeviceProvider: DeviceProvider, @unchecked Sendable {

    private let storage: KeychainStorageProvider
    /// The Keychain account of the device ID. Storage `clear()` never removes it.
    static let deviceIdentifierKey = "syzygy.device.uuid"

    private let lock = NSLock()
    private var _cachedDeviceId: String?
    private var _temporaryDeviceId: String?

    /// Initialises the provider.
    /// - Parameter storage: The Keychain storage used to persist the device ID.
    public init(storage: KeychainStorageProvider = KeychainStorageProvider()) {
        self.storage = storage
    }

    public var deviceId: String {
        lock.withLock {
            if let cached = _cachedDeviceId { return cached }
            let newId = SyzygyID<PlatformDeviceProvider>.generate().rawValue
            do {
                if let data = try storage.read(Self.deviceIdentifierKey),
                   let stored: String = try? StorageCodec.decode(data, key: Self.deviceIdentifierKey) {
                    _cachedDeviceId = stored
                    return stored
                }
                try storage.write(StorageCodec.encode(newId), account: Self.deviceIdentifierKey)
                _cachedDeviceId = newId
                return newId
            } catch {
                // Keychain unavailable (for example before first unlock): use a temporary ID and
                // try the stored one again next time.
                let temporary = _temporaryDeviceId ?? newId
                _temporaryDeviceId = temporary
                return temporary
            }
        }
    }

    public var platform: String { "ios" }

    public var osVersion: String {
        ProcessInfo.processInfo.operatingSystemVersionString
    }

    public var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    }

    public var isSimulator: Bool {
#if targetEnvironment(simulator)
        return true
#else
        return false
#endif
    }

    // MARK: - Legacy compat properties

    /// The device model name.
    public var model: String {
#if canImport(UIKit)
        return onMain { UIDevice.current.model }
#else
        return "Mac"
#endif
    }

    /// The operating system name.
    public var systemName: String {
#if canImport(UIKit)
        return onMain { UIDevice.current.systemName }
#else
        return "macOS"
#endif
    }

    /// Alias for `osVersion` for backward compatibility.
    public var systemVersion: String { osVersion }

    /// The vendor identifier if available.
    public var identifierForVendor: String? {
#if canImport(UIKit)
        return onMain { UIDevice.current.identifierForVendor?.uuidString }
#else
        return nil
#endif
    }
}
