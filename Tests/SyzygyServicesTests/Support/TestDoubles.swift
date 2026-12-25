import Foundation
import SyzygyFoundation
import Security
@testable import SyzygyServices

/// False in SwiftPM test bundles on the iOS Simulator, which have no Keychain entitlement.
let keychainIsAvailable: Bool = {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.test.probe"
    ]
    return SecItemCopyMatching(query as CFDictionary, nil) != errSecMissingEntitlement
}()

/// Thread-safe box for values captured in closures.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value { lock.withLock { stored } }

    @discardableResult
    func mutate<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock { body(&stored) }
    }
}

/// Holds callers until `open()`.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}

struct StorageFailure: Error {}

/// Storage with a slow first read and write failures on demand.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
final class TestStorage: SyzygyFoundation.StorageProvider, @unchecked Sendable {
    private let values = Locked<[String: Data]>([:])
    let readGate: Gate?
    let failWrites = Locked(false)
    let failReads = Locked(false)

    init(token: AuthToken? = nil, readGate: Gate? = nil) {
        self.readGate = readGate
        if let token, let data = try? JSONEncoder().encode(token) {
            values.mutate { $0[SyzygyAuthProvider.tokenStorageIdentifier] = data }
        }
    }

    var storedToken: AuthToken? {
        values.value[SyzygyAuthProvider.tokenStorageIdentifier]
            .flatMap { try? JSONDecoder().decode(AuthToken.self, from: $0) }
    }

    func get<T: Codable & Sendable>(_ key: StorageKey<T>) async throws -> T? {
        let data = values.value[key.identifier]
        await readGate?.wait()
        if failReads.value { throw StorageFailure() }
        return try data.map { try JSONDecoder().decode(T.self, from: $0) }
    }

    func set<T: Codable & Sendable>(_ value: T, for key: StorageKey<T>) async throws {
        if failWrites.value { throw StorageFailure() }
        let data = try JSONEncoder().encode(value)
        values.mutate { $0[key.identifier] = data }
    }

    func remove<T: Codable & Sendable>(_ key: StorageKey<T>) async throws {
        if failWrites.value { throw StorageFailure() }
        values.mutate { $0[key.identifier] = nil }
    }

    func clear() async throws {
        values.mutate { $0.removeAll() }
    }
}

/// A `NetworkClientProtocol` driven by a closure, recording each request.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
final class FakeClient: NetworkClientProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (NetworkRequest, Int) async throws -> NetworkResponse

    private let log = Locked<[NetworkRequest]>([])
    private let handler: Handler
    let disposed = Locked(false)

    init(_ handler: @escaping Handler) { self.handler = handler }

    var requests: [NetworkRequest] { log.value }

    func execute(_ request: NetworkRequest) async throws -> NetworkResponse {
        let number = log.mutate { requests -> Int in
            requests.append(request)
            return requests.count
        }
        return try await handler(request, number)
    }

    func dispose() { disposed.mutate { $0 = true } }

    static func ok(_ json: String = "{}") -> NetworkResponse {
        NetworkResponse(statusCode: 200, data: Data(json.utf8), headers: [:])
    }

    static func error(_ status: Int) -> NetworkServiceError {
        .status(NetworkResponse(statusCode: status, data: Data(), headers: [:]))
    }
}

struct FakeBiometrics: BiometricAuthenticator {
    let available: Bool
    let result: Bool
    func isAvailable() -> Bool { available }
    func authenticate(reason: String) async -> Bool { result }
}

/// Polls until `condition` is true or about three seconds pass.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<600 {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return false
}
