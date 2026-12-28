import Foundation
import SyzygyFoundation

/// Wraps a `NetworkClientProtocol` and adds `Authorization: Bearer <access>` to requests for
/// allowed hosts.
///
/// - The header is added only to `https` URLs whose host is in `allowedHosts`: an exact host, or
///   `*.example.com` for subdomains only. A caller's own `Authorization` header is never replaced.
/// - An expired token is refreshed before sending.
/// - A 401 for a request authorised here refreshes once (or uses an already newer token) and
///   resends once. A second 401, or a failed refresh, throws the 401.
///
/// `base` must not forward `Authorization` across redirects to another origin.
/// `URLSessionNetworkClient` already removes it.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public final class AuthenticatedNetworkClient: NetworkClientProtocol, @unchecked Sendable {

    let base: any NetworkClientProtocol
    private let auth: any SyzygyFoundation.AuthProvider
    private let allowedHosts: [String]
    private let lock = NSLock()
    private var disposed = false
    private let timeProvider: (any TimeProvider)?

    public convenience init(
        base: any NetworkClientProtocol,
        auth: any SyzygyFoundation.AuthProvider,
        allowedHosts: [String]
    ) {
        self.init(base: base, auth: auth, allowedHosts: allowedHosts, expiryClock: nil)
    }

    /// As above, reading token expiry from `timeProvider`. Without it, a `SyzygyAuthProvider`'s own
    /// clock is used, and the system clock for any other provider.
    public convenience init(
        base: any NetworkClientProtocol,
        auth: any SyzygyFoundation.AuthProvider,
        allowedHosts: [String],
        timeProvider: any TimeProvider
    ) {
        self.init(base: base, auth: auth, allowedHosts: allowedHosts, expiryClock: timeProvider)
    }

    private init(
        base: any NetworkClientProtocol,
        auth: any SyzygyFoundation.AuthProvider,
        allowedHosts: [String],
        expiryClock: (any TimeProvider)?
    ) {
        self.timeProvider = expiryClock
        self.base = base
        self.auth = auth
        self.allowedHosts = allowedHosts.map { $0.lowercased() }
    }

    /// Stops this wrapper. The `base` client belongs to the app and is not disposed.
    public func dispose() {
        lock.withLock { disposed = true }
    }

    public func execute(_ request: NetworkRequest) async throws -> NetworkResponse {
        guard !lock.withLock({ disposed }) else { throw NetworkServiceError.disposed }
        let callerAuthorised = request.headers.keys.contains {
            $0.caseInsensitiveCompare("Authorization") == .orderedSame
        }
        guard !callerAuthorised, isAllowed(request.url) else {
            return try await base.execute(request)
        }

        if let restoring = auth as? SyzygyAuthProvider { await restoring.restore() }

        // Refresh first when the token is expired, or join a refresh already running.
        var refreshFailed = false
        var token = auth.state.token
        if auth.state == .refreshing || token.map(isExpired) == true {
            do {
                token = try await auth.refresh()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                refreshFailed = true
                token = auth.state.token
            }
        }
        guard let token else { return try await base.execute(request) }

        let original: NetworkServiceError
        do {
            return try await send(request, token: token)
        } catch let error as NetworkServiceError where error.statusCode == 401 || error.code == .unauthenticated {
            original = error
        }
        guard !refreshFailed, let newer = await replacement(for: token) else { throw original }
        try Task.checkCancellation()
        return try await send(request, token: newer)
    }

    // MARK: - Private

    private func isExpired(_ token: AuthToken) -> Bool {
        if let timeProvider {
            let now = timeProvider.now()
            return token.expiresAt.map { $0 < now } ?? false
        }
        return (auth as? SyzygyAuthProvider)?.isExpired(token) ?? token.isExpired
    }

    private func send(_ request: NetworkRequest, token: AuthToken) async throws -> NetworkResponse {
        var authorised = request
        authorised.headers["Authorization"] = "Bearer \(token.accessToken)"
        let response = try await base.execute(authorised)
        // Custom clients may return a 401 instead of throwing it.
        if response.statusCode == 401 { throw NetworkServiceError.status(response) }
        return response
    }

    /// A token to resend with after `used` was rejected, or `nil` to give up.
    private func replacement(for used: AuthToken) async -> AuthToken? {
        switch auth.state {
        case .unauthenticated:
            return nil
        case .authenticated(let current) where current.accessToken != used.accessToken:
            return current
        default:
            return try? await auth.refresh()
        }
    }

    private func isAllowed(_ string: String) -> Bool {
        guard let url = URL(string: string), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        return allowedHosts.contains { pattern in
            guard pattern.hasPrefix("*.") else { return host == pattern }
            let suffix = pattern.dropFirst()
            return suffix.count > 1 && host.count > suffix.count && host.hasSuffix(suffix)
        }
    }
}
