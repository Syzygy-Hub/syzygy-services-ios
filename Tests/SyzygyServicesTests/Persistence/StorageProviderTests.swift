import Testing
import Foundation
import Security
@testable import SyzygyServices
import SyzygyFoundation

private func suite() -> UserDefaults {
    UserDefaults(suiteName: "test.storage.\(UUID().uuidString)") ?? .standard
}

private func service() -> String { "com.test.keychain.\(UUID().uuidString)" }

@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
private func expectDecodingError<T: Codable & Sendable>(
    _ provider: any SyzygyFoundation.StorageProvider, _ key: StorageKey<T>
) async {
    do {
        _ = try await provider.get(key)
        Issue.record("Expected a decoding error")
    } catch let error as SyzygyStorageError {
        #expect(error.code == .decodingFailed)
        let detail = (error.underlyingError as? StorageServiceError)?.message ?? ""
        #expect(detail.contains(key.identifier) && detail.contains("\(T.self)"))
        #expect(!detail.contains("not_a_number"))
    } catch {
        Issue.record("Unexpected error: \(error)")
    }
}

@Suite("StorageProvider")
struct StorageProviderTests {

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("UserDefaults: round-trip, default value, remove and type mismatch")
    func userDefaults() async throws {
        let provider = UserDefaultsStorageProvider(defaults: suite())
        let key = StorageKey<String>(identifier: "greeting")
        #expect(try await provider.get(key) == nil)
        #expect(try await provider.get(StorageKey<Int>(identifier: "count", defaultValue: 42)) == 42)
        try await provider.set("not_a_number", for: key)
        #expect(try await provider.get(key) == "not_a_number")
        await expectDecodingError(provider, StorageKey<Int>(identifier: "greeting"))
        try await provider.remove(key)
        #expect(try await provider.get(key) == nil)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("UserDefaults clear() removes only what the provider wrote")
    func userDefaultsClear() async throws {
        let defaults = suite()
        defaults.set("app", forKey: "app.setting")
        defaults.set("device", forKey: "syzygy.device.uuid")
        let key = StorageKey<Int>(identifier: "mine")
        try await UserDefaultsStorageProvider(defaults: defaults).set(1, for: key)
        let provider = UserDefaultsStorageProvider(defaults: defaults)
        try await provider.clear()
        try await provider.clear()
        #expect(defaults.object(forKey: "mine") == nil)
        #expect(defaults.string(forKey: "app.setting") == "app")
        #expect(defaults.string(forKey: "syzygy.device.uuid") == "device")
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Keychain: round-trip, overwrite, remove and type mismatch", .enabled(if: keychainIsAvailable))
    func keychain() async throws {
        let provider = KeychainStorageProvider(service: service())
        let key = StorageKey<String>(identifier: "secret")
        #expect(try await provider.get(key) == nil)
        try await provider.set("one", for: key)
        try await provider.set("not_a_number", for: key)
        #expect(try await provider.get(key) == "not_a_number")
        await expectDecodingError(provider, StorageKey<Bool>(identifier: "secret"))
        try await provider.remove(key)
        try await provider.remove(key)
        #expect(try await provider.get(key) == nil)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Keychain clear() removes only its service and keeps the device ID", .enabled(if: keychainIsAvailable))
    func keychainClear() async throws {
        let mine = KeychainStorageProvider(service: service())
        let other = KeychainStorageProvider(service: service())
        let key = StorageKey<String>(identifier: "k1")
        let device = StorageKey<String>(identifier: "syzygy.device.uuid")
        try await mine.set("a", for: key)
        try await mine.set("id", for: device)
        try await other.set("b", for: key)
        try await mine.clear()
        try await mine.clear()
        #expect(try await mine.get(key) == nil)
        #expect(try await mine.get(device) == "id")
        #expect(try await other.get(key) == "b")
        try await mine.remove(device)
        try await other.clear()
    }

    @Test("Keychain default accessibility is AfterFirstUnlockThisDeviceOnly")
    func accessibility() {
        #expect(KeychainAccessibility.afterFirstUnlockThisDeviceOnly.attribute
            == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly)
    }
}
