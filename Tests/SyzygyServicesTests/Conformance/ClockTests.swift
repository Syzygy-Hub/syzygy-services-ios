import Testing
import Foundation
@testable import SyzygyServices
@testable import SyzygyServicesTesting
import SyzygyFoundation

private final class DurationLogger: LoggerProtocol, @unchecked Sendable {
    let durations = Locked<[String]>([])
    func log(_ entry: LogEntry) {
        if let value = entry.metadata["durationMs"] { durations.mutate { $0.append(value) } }
    }
}

/// Moves the clock by 250 ms while a request is in flight.
private final class AdvancingProtocol: URLProtocol, @unchecked Sendable {
    static let clock = ManualTimeProvider()
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        Self.clock.advance(by: 250)
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("Injected clock")
struct ClockTests {

    private let clock = ManualTimeProvider()

    private func makeAuth(_ client: FakeClient, token: AuthToken? = nil) -> SyzygyAuthProvider {
        SyzygyAuthProvider(
            storage: TestStorage(token: token),
            refreshConfig: TokenRefreshConfig(endpoint: "https://id.test/token"),
            networkClient: client,
            timeProvider: clock
        )
    }

    @Test("Token expiry is written and read with the clock")
    func tokenExpiry() async throws {
        let client = FakeClient { _, _ in FakeClient.ok(#"{"access_token":"a","expires_in":60}"#) }
        let auth = makeAuth(client)
        await auth.restore()
        auth.authenticate(token: AuthToken(accessToken: "old", refreshToken: "r"))
        let token = try await auth.refresh()
        #expect(token.expiresAt?.millisecondsSinceEpoch == 1_060_000)
        #expect(!auth.isExpired(token))
        clock.advance(by: 60_001)
        #expect(auth.isExpired(token))
    }

    @Test("A restored token is expired or not by the clock", arguments: [(999_999, true), (1_000_001, false)])
    func restoredState(expiry: Int, expired: Bool) async {
        let token = AuthToken(
            accessToken: "a", expiresAt: SyzygyTimestamp(millisecondsSinceEpoch: Int64(expiry))
        )
        let auth = makeAuth(FakeClient { _, _ in FakeClient.ok() }, token: token)
        await auth.restore()
        #expect(auth.state == (expired ? .expired(token: token) : .authenticated(token: token)))
    }

    @Test("The authenticated client refreshes when the provider's clock says the token expired")
    func authenticatedClient() async throws {
        let client = FakeClient { request, _ in
            request.url.hasSuffix("/token")
                ? FakeClient.ok(#"{"access_token":"new","expires_in":60}"#) : FakeClient.ok()
        }
        let auth = makeAuth(client)
        await auth.restore()
        auth.authenticate(token: AuthToken(
            accessToken: "old", refreshToken: "r",
            expiresAt: SyzygyTimestamp(millisecondsSinceEpoch: 1_005_000)
        ))
        let api = AuthenticatedNetworkClient(base: client, auth: auth, allowedHosts: ["h.test"])
        let request = NetworkRequest(url: "https://h.test/me", method: .get)
        _ = try await api.execute(request)
        #expect(client.requests.count == 1)
        clock.advance(by: 10_000)
        _ = try await api.execute(request)
        #expect(client.requests.count == 3)
        #expect(client.requests.last?.headers["Authorization"] == "Bearer new")
    }

    @Test("Remote config age and lastFetchDate come from the clock")
    func remoteConfig() async {
        let client = FakeClient { _, _ in FakeClient.ok(#"{"n":1}"#) }
        let provider = NetworkedRemoteConfigProvider(
            client: client, endpoint: "https://h.test/c", cacheTtlSeconds: 60, timeProvider: clock
        )
        await provider.fetch()
        #expect(provider.lastFetchDate == Date(timeIntervalSince1970: 1_000))
        clock.advance(by: 59_999)
        await provider.fetch()
        #expect(client.requests.count == 1)
        clock.advance(by: 1)
        await provider.fetch()
        #expect(client.requests.count == 2)
    }

    @Test("Test doubles stamp with the clock")
    func testDoubles() async {
        let config = InMemoryRemoteConfigProvider(timeProvider: clock)
        await config.fetch()
        #expect(config.lastFetchDate == Date(timeIntervalSince1970: 1_000))
        let reporter = ConsoleCrashReporter(timeProvider: clock)
        reporter.logger = { _ in }
        reporter.leaveBreadcrumb(message: "one")
        #expect(reporter.currentBreadcrumbs().map(\.timestamp) == [Date(timeIntervalSince1970: 1_000)])
    }

    @Test("Logged durations come from the clock")
    func loggedDuration() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AdvancingProtocol.self]
        let logger = DurationLogger()
        let client = URLSessionNetworkClient(
            configuration: configuration, logger: logger, timeProvider: AdvancingProtocol.clock
        )
        defer { client.dispose() }
        _ = try await client.execute(NetworkRequest(url: "https://h.test/", method: .get))
        #expect(logger.durations.value == ["250"])
    }
}
