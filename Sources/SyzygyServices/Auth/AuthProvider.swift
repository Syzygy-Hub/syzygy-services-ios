import Foundation
import Combine
import SyzygyFoundation

// MARK: - SyzygyAuthProvider

/// A `SyzygyFoundation.AuthProvider` that keeps the token in secure storage and refreshes it.
///
/// - The stored token is loaded asynchronously: `await restore()` before relying on `state` at
///   launch. `authenticate` and `signOut` called earlier win over the stored value.
/// - State changes at once; storage writes happen in call order (`await waitForPendingWrites()`).
/// - Concurrent `refresh()` calls share one request.
/// - `refresh()` returns after the new token has been written, or the rejected one removed.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public final class SyzygyAuthProvider: SyzygyFoundation.AuthProvider, @unchecked Sendable {

    /// The storage identifier of the persisted `AuthToken`.
    public static let tokenStorageIdentifier = "com.syzygy.auth.token"
    private static var tokenKey: StorageKey<AuthToken> { StorageKey(identifier: tokenStorageIdentifier) }

    private let subject = CurrentValueSubject<AuthState, Never>(.unauthenticated)
    private let storage: any SyzygyFoundation.StorageProvider
    private let refreshConfig: TokenRefreshConfig?
    private let networkClient: any NetworkClientProtocol
    private let biometrics: any BiometricAuthenticator
    private let logger: (any LoggerProtocol)?
    private let writer: SerialWriter
    private let timeProvider: any TimeProvider

    // Recursive, so a state subscriber may call back into the provider.
    private let lock = NSRecursiveLock()
    private var token: AuthToken?
    /// Increments on `authenticate` and `signOut`, so older work can tell it has been overtaken.
    private var generation = 0
    private var restoreTask: Task<Bool, Never>?
    private var inFlight: (id: UUID, generation: Int, task: Task<AuthToken, any Error>)?

    /// The Combine publisher for auth state changes.
    public var statePublisher: AnyPublisher<AuthState, Never> {
        subject.eraseToAnyPublisher()
    }

    /// The current auth state.
    public var state: AuthState {
        lock.withLock { subject.value }
    }

    /// Initialises the provider and starts restoring the stored token.
    /// - Parameters:
    ///   - storage: Where the token is persisted. Defaults to the Keychain.
    ///   - refreshConfig: How to refresh; without it `refresh()` throws `refreshNotConfigured`.
    ///   - networkClient: A plain client for the refresh request. `URLSessionNetworkClient`
    ///     refuses redirects for it; a custom client must not follow them either.
    ///   - biometricAuthenticator: Used by the biometric methods.
    ///   - logger: Optional logger for storage failures.
    public convenience init(
        storage: any SyzygyFoundation.StorageProvider = KeychainStorageProvider(),
        refreshConfig: TokenRefreshConfig? = nil,
        networkClient: any NetworkClientProtocol = URLSessionNetworkClient(),
        biometricAuthenticator: any BiometricAuthenticator = LocalBiometricAuthenticator(),
        logger: (any LoggerProtocol)? = nil
    ) {
        self.init(
            storage: storage, refreshConfig: refreshConfig, networkClient: networkClient,
            biometricAuthenticator: biometricAuthenticator, logger: logger,
            timeProvider: SystemTimeProvider()
        )
    }

    /// As above, reading token expiry from `timeProvider` instead of the system clock.
    public init(
        storage: any SyzygyFoundation.StorageProvider = KeychainStorageProvider(),
        refreshConfig: TokenRefreshConfig? = nil,
        networkClient: any NetworkClientProtocol = URLSessionNetworkClient(),
        biometricAuthenticator: any BiometricAuthenticator = LocalBiometricAuthenticator(),
        logger: (any LoggerProtocol)? = nil,
        timeProvider: any TimeProvider
    ) {
        self.timeProvider = timeProvider
        self.storage = storage
        self.refreshConfig = refreshConfig
        self.networkClient = networkClient
        self.biometrics = biometricAuthenticator
        self.logger = logger
        self.writer = SerialWriter(logger: logger)
        lock.withLock { restoreTask = makeRestoreTask() }
    }

    /// Loads the stored token. Safe to call any number of times; a failed read is tried again.
    public func restore() async {
        guard let task = lock.withLock({ restoreTask }) else { return }
        if await task.value { return }
        lock.withLock {
            // Only one caller replaces a failed attempt.
            if restoreTask == task, generation == 0 { restoreTask = makeRestoreTask() }
        }
        _ = await lock.withLock { restoreTask }?.value
    }

    /// Waits until the storage writes requested so far have finished.
    public func waitForPendingWrites() async {
        await writer.wait()
    }

    /// Stores the given token and transitions to `.authenticated`.
    public func authenticate(token: AuthToken) {
        lock.withLock {
            generation += 1
            self.token = token
            persist(token)
            subject.send(.authenticated(token: token))
        }
    }

    /// Signs out and transitions to `.unauthenticated`.
    public func signOut() {
        lock.withLock {
            generation += 1
            token = nil
            deleteStoredToken()
            subject.send(.unauthenticated)
        }
    }

    /// Refreshes the access token.
    ///
    /// - A 400 or 401 from the endpoint deletes the token and signs out.
    /// - Any other failure keeps the token (`.authenticated`, or `.expired` if past its expiry).
    /// - `signOut()` during the call makes it throw `AuthProviderError.cancelled`.
    /// - `authenticate(token:)` during the call wins: that newer token is returned.
    @discardableResult
    public func refresh() async throws -> AuthToken {
        await restore()
        let task = try lock.withLock { () throws -> Task<AuthToken, any Error> in
            // Not joined after a sign-in or sign-out: it was started for the old token.
            if let running = inFlight, running.generation == generation { return running.task }
            guard let refreshConfig, !refreshConfig.endpoint.isEmpty,
                  let current = token, let refreshToken = current.refreshToken, !refreshToken.isEmpty else {
                throw AuthProviderError.refreshNotConfigured
            }
            let id = UUID()
            let started = generation
            subject.send(.refreshing)
            let task = Task {
                defer { self.finish(id) }
                return try await self.performRefresh(refreshConfig, refreshToken, generation: started)
            }
            inFlight = (id, started, task)
            return task
        }
        return try await task.value
    }

    /// Returns `true` if the token was refreshed.
    public func refreshToken() async -> Bool {
        do {
            try await refresh()
            return true
        } catch {
            return false
        }
    }

    // MARK: - Biometrics

    /// Whether biometric authentication is available and enrolled.
    public func canUseBiometric() -> Bool {
        biometrics.isAvailable()
    }

    /// Shows the biometric prompt. Returns `false` on failure, cancellation or unavailability.
    ///
    /// This is only a yes/no check inside the app: it does not encrypt or bind the stored token, and
    /// a jailbroken or modified app can bypass it. The server must verify anything sensitive.
    public func authenticateWithBiometric(reason: String) async -> Bool {
        guard biometrics.isAvailable() else { return false }
        return await biometrics.authenticate(reason: reason)
    }

    // MARK: - JWT Helpers

    /// Decodes the `exp` claim of a JWT (base64url, padded or not).
    /// Returns nil if the claim is absent or the JWT is malformed.
    public static func expiryDate(from jwt: String) -> Date? {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        let payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
            .replacingOccurrences(of: "=", with: "")
        let padded = payload + String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: padded),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = json["exp"] as? TimeInterval else {
            return nil
        }
        return Date(timeIntervalSince1970: exp)
    }

    // MARK: - Private

    /// The task's value is `false` when the storage read failed.
    private func makeRestoreTask() -> Task<Bool, Never> {
        let storage = storage
        let logger = logger
        return Task { [weak self] in
            do {
                let stored = try await storage.get(Self.tokenKey)
                self?.apply(restored: stored)
                return true
            } catch {
                let code = (error as? any SyzygyError)?.code.rawValue ?? "unknown"
                logger?.error("Could not restore the stored token", metadata: ["code": code])
                return false
            }
        }
    }

    private func apply(restored: AuthToken?) {
        lock.withLock {
            guard generation == 0, let restored else { return }
            token = restored
            subject.send(settledState(restored))
        }
    }

    /// `AuthToken.isExpired`, read from this provider's clock.
    func isExpired(_ token: AuthToken) -> Bool {
        let now = timeProvider.now()
        return token.expiresAt.map { $0 < now } ?? false
    }

    private func settledState(_ token: AuthToken) -> AuthState {
        isExpired(token) ? .expired(token: token) : .authenticated(token: token)
    }

    private func performRefresh(
        _ config: TokenRefreshConfig,
        _ refreshToken: String,
        generation started: Int
    ) async throws -> AuthToken {
        let outcome: Result<AuthToken, any Error>
        do {
            let response = try await sendRefresh(config.request(refreshToken: refreshToken))
            guard response.isSuccess else { throw NetworkServiceError.status(response) }
            outcome = .success(try TokenRefreshConfig.token(
                from: response.data, keeping: refreshToken, now: timeProvider.now()
            ))
        } catch {
            outcome = .failure(error)
        }

        lock.withLock {
            // Signed out or re-authenticated while the request was running: the outcome is stale.
            guard generation == started else { return }
            switch outcome {
            case .success(let fresh):
                token = fresh
                persist(fresh)
                subject.send(.authenticated(token: fresh))
            case .failure(let error):
                let status = (error as? NetworkServiceError)?.statusCode
                if status == 400 || status == 401 {
                    token = nil
                    deleteStoredToken()
                    subject.send(.unauthenticated)
                } else if let token {
                    subject.send(settledState(token))
                }
            }
        }
        // The new token is stored, or the rejected one removed, before the caller hears back.
        await writer.wait()

        return try lock.withLock {
            // `signOut()` or `authenticate(token:)` during the request or the write wins.
            guard generation == started else {
                guard let newer = token else { throw AuthProviderError.cancelled }
                return newer
            }
            return try outcome.get()
        }
    }

    /// The body holds the refresh token, so redirects are refused. Custom clients must do the same
    /// themselves; a 3xx they return is treated as a failure.
    private func sendRefresh(_ request: NetworkRequest) async throws -> NetworkResponse {
        var client = networkClient
        // A refresh goes through the plain client, never the authenticated one.
        while let wrapper = client as? AuthenticatedNetworkClient { client = wrapper.base }
        if let urlSessionClient = client as? URLSessionNetworkClient {
            return try await urlSessionClient.execute(request, followRedirects: false)
        }
        return try await client.execute(request)
    }

    private func finish(_ id: UUID) {
        lock.withLock {
            if inFlight?.id == id { inFlight = nil }
        }
    }

    private func persist(_ token: AuthToken) {
        let storage = storage
        writer.enqueue("save token") { try await storage.set(token, for: Self.tokenKey) }
    }

    private func deleteStoredToken() {
        let storage = storage
        writer.enqueue("delete token") { try await storage.remove(Self.tokenKey) }
    }
}

// MARK: - Errors

/// Errors produced by `SyzygyAuthProvider`.
public enum AuthProviderError: SyzygyError, Equatable {
    /// Refresh needs a `TokenRefreshConfig` and a stored refresh token.
    case refreshNotConfigured
    /// The refresh response could not be read. The token is kept.
    case invalidRefreshResponse
    /// The session was signed out while refreshing.
    case cancelled

    public var code: SyzygyErrorCode {
        switch self {
        case .refreshNotConfigured: return SyzygyErrorCode(rawValue: "refresh_not_configured")
        case .invalidRefreshResponse: return .decodingFailed
        case .cancelled: return .cancelled
        }
    }

    public var message: String {
        switch self {
        case .refreshNotConfigured: return "Token refresh is not configured."
        case .invalidRefreshResponse: return "The token refresh response could not be read."
        case .cancelled: return "The token refresh was cancelled by sign-out."
        }
    }

    public var severity: SyzygyErrorSeverity { self == .cancelled ? .info : .error }

    public var underlyingError: (any Error)? { nil }
}
