import Testing
import Foundation
import Combine
@testable import SyzygyServices
import SyzygyFoundation

private let config = TokenRefreshConfig(endpoint: "https://id.example.com/token")

private func token(expired: Bool = false, refresh: String? = "r1") -> AuthToken {
    let offset: Int64 = expired ? -60_000 : 3_600_000
    return AuthToken(
        accessToken: "a1", refreshToken: refresh,
        expiresAt: SyzygyTimestamp(millisecondsSinceEpoch: SyzygyTimestamp.now().millisecondsSinceEpoch + offset)
    )
}

@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
private func makeProvider(
    _ storage: TestStorage,
    client: any NetworkClientProtocol,
    config refresh: TokenRefreshConfig? = config
) async -> SyzygyAuthProvider {
    let provider = SyzygyAuthProvider(
        storage: storage, refreshConfig: refresh, networkClient: client,
        biometricAuthenticator: FakeBiometrics(available: false, result: true)
    )
    await provider.restore()
    return provider
}

/// A client whose response is held until the returned gate opens.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
private func heldClient(status: Int = 200) -> (FakeClient, Gate) {
    let gate = Gate()
    let client = FakeClient { _, _ in
        await gate.wait()
        if status != 200 { throw FakeClient.error(status) }
        return FakeClient.ok(#"{"access_token":"a2"}"#)
    }
    return (client, gate)
}

@Suite("AuthProvider")
struct AuthProviderTests {

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("refresh-form: the request is a form POST with the refresh grant")
    func refreshForm() async throws {
        let client = FakeClient { _, _ in FakeClient.ok(#"{"access_token":"a2"}"#) }
        let provider = await makeProvider(TestStorage(token: token()), client: client)
        try await provider.refresh()
        let request = try #require(client.requests.first)
        #expect(request.method == .post)
        #expect(request.url == config.endpoint)
        #expect(request.headers["Content-Type"] == "application/x-www-form-urlencoded")
        #expect(request.body.map { String(decoding: $0, as: UTF8.self) }
            == "grant_type=refresh_token&refresh_token=r1")
    }

    @Test("Form fields are percent-encoded; client_id and extras follow; extras cannot override")
    func refreshFormEncoding() throws {
        let custom = TokenRefreshConfig(
            endpoint: "https://x", clientId: "app",
            extraParameters: ["scope": "a b+c&d=e", "grant_type": "password"]
        )
        let request = try custom.request(refreshToken: "r/1+")
        #expect(request.body.map { String(decoding: $0, as: UTF8.self) }
            == "grant_type=refresh_token&refresh_token=r%2F1%2B&client_id=app&scope=a%20b%2Bc%26d%3De")
    }

    @Test("JSON encoding sends the same fields")
    func refreshJSONEncoding() throws {
        let custom = TokenRefreshConfig(endpoint: "https://x", clientId: "app", encoding: .json)
        let request = try custom.request(refreshToken: "r1")
        #expect(request.headers["Content-Type"] == "application/json")
        let body = try #require(request.body)
        let fields = try JSONSerialization.jsonObject(with: body) as? [String: String]
        #expect(fields == ["grant_type": "refresh_token", "refresh_token": "r1", "client_id": "app"])
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("refresh-keeps-token: a response without refresh_token keeps the old one and the whole token is saved")
    func refreshKeepsToken() async throws {
        let storage = TestStorage(token: token(expired: true))
        let client = FakeClient { _, _ in FakeClient.ok(#"{"access_token":"a2","expires_in":"3600"}"#) }
        let provider = await makeProvider(storage, client: client)
        let fresh = try await provider.refresh()
        #expect(fresh.accessToken == "a2")
        #expect(fresh.refreshToken == "r1")
        #expect(fresh.expiresAt != nil && !fresh.isExpired)
        #expect(storage.storedToken == fresh)
        #expect(provider.state == .authenticated(token: fresh))
    }

    @Test("expires_in accepts numbers and numeric strings, not booleans")
    func expiresInTypes() throws {
        for (raw, expected) in [("60", true), (#""60""#, true), ("true", false), (#""soon""#, false)] {
            let data = Data(#"{"access_token":"a","expires_in":\#(raw)}"#.utf8)
            let parsed = try TokenRefreshConfig.token(from: data, keeping: "r")
            #expect((parsed.expiresAt != nil) == expected, "expires_in \(raw)")
        }
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("refresh-401 and 400 delete the token and sign out", arguments: [400, 401])
    func refreshRejected(status: Int) async {
        let storage = TestStorage(token: token())
        let provider = await makeProvider(storage, client: FakeClient { _, _ in throw FakeClient.error(status) })
        await #expect(throws: NetworkServiceError.self) { try await provider.refresh() }
        #expect(provider.state == .unauthenticated)
        #expect(storage.storedToken == nil)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("refresh-offline: an expired token is kept and the state is expired")
    func refreshOffline() async {
        let stored = token(expired: true)
        let storage = TestStorage(token: stored)
        let provider = await makeProvider(storage, client: FakeClient { _, _ in throw URLError(.notConnectedToInternet) })
        await #expect(throws: URLError.self) { try await provider.refresh() }
        #expect(provider.state == .expired(token: stored))
        #expect(storage.storedToken == stored)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("refresh-503, 408 and 429 keep a valid token", arguments: [408, 429, 503])
    func refreshServerError(status: Int) async {
        let stored = token()
        let storage = TestStorage(token: stored)
        let provider = await makeProvider(storage, client: FakeClient { _, _ in throw FakeClient.error(status) })
        await #expect(throws: NetworkServiceError.self) { try await provider.refresh() }
        #expect(provider.state == .authenticated(token: stored))
        #expect(storage.storedToken == stored)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("A non-2xx or unreadable response is never success", arguments: [(302, "{\"access_token\":\"x\"}"), (200, "<html>")])
    func refreshBadResponse(status: Int, body: String) async {
        let stored = token()
        let client = FakeClient { _, _ in NetworkResponse(statusCode: status, data: Data(body.utf8), headers: [:]) }
        let provider = await makeProvider(TestStorage(token: stored), client: client)
        await #expect(throws: (any Error).self) { try await provider.refresh() }
        #expect(provider.state == .authenticated(token: stored))
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("refresh-single-flight: concurrent calls share one request and result")
    func singleFlight() async throws {
        let (client, gate) = heldClient()
        let provider = await makeProvider(TestStorage(token: token()), client: client)
        async let first = provider.refresh()
        #expect(await eventually { client.requests.count == 1 })
        async let second = provider.refresh()
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(provider.state == .refreshing)
        await gate.open()
        let results = try await [first, second]
        #expect(results[0] == results[1])
        #expect(client.requests.count == 1)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("refresh-signout: signing out discards the result and refresh throws cancelled", arguments: [200, 401, 503])
    func signOutDuringRefresh(status: Int) async {
        let storage = TestStorage(token: token())
        let (client, gate) = heldClient(status: status)
        let provider = await makeProvider(storage, client: client)
        let pending = Task { try await provider.refresh() }
        #expect(await eventually { client.requests.count == 1 })
        provider.signOut()
        await gate.open()
        await #expect(throws: AuthProviderError.cancelled) { _ = try await pending.value }
        await provider.waitForPendingWrites()
        #expect(provider.state == .unauthenticated)
        #expect(storage.storedToken == nil)
        #expect(AuthProviderError.cancelled.code == .cancelled)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("authenticate() during a refresh wins over its result", arguments: [200, 401])
    func authenticateDuringRefresh(status: Int) async throws {
        let storage = TestStorage(token: token())
        let (client, gate) = heldClient(status: status)
        let provider = await makeProvider(storage, client: client)
        let pending = Task { try await provider.refresh() }
        #expect(await eventually { client.requests.count == 1 })
        let newer = AuthToken(accessToken: "new-login", refreshToken: "r9")
        provider.authenticate(token: newer)
        await gate.open()
        #expect(try await pending.value == newer)
        await provider.waitForPendingWrites()
        #expect(provider.state == .authenticated(token: newer))
        #expect(storage.storedToken == newer)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("No refresh token or no config throws and changes nothing")
    func notConfigured() async {
        let cases: [(AuthToken, TokenRefreshConfig?)] = [(token(refresh: nil), config), (token(), nil)]
        for (stored, refresh) in cases {
            let storage = TestStorage(token: stored)
            let client = FakeClient { _, _ in FakeClient.ok() }
            let provider = await makeProvider(storage, client: client, config: refresh)
            await #expect(throws: AuthProviderError.refreshNotConfigured) { try await provider.refresh() }
            #expect(provider.state == .authenticated(token: stored))
            #expect(storage.storedToken == stored)
            #expect(client.requests.isEmpty)
        }
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("refresh() waits for the stored token to be restored")
    func refreshAwaitsRestore() async throws {
        let gate = Gate()
        let client = FakeClient { _, _ in FakeClient.ok(#"{"access_token":"a2"}"#) }
        let provider = SyzygyAuthProvider(
            storage: TestStorage(token: token(), readGate: gate), refreshConfig: config, networkClient: client
        )
        #expect(provider.state == .unauthenticated)
        let pending = Task { try await provider.refresh() }
        await gate.open()
        #expect(try await pending.value.accessToken == "a2")
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("signOut() or authenticate() before restore finishes wins over the stored value")
    func earlyCallsBeatRestore() async {
        for signsOut in [true, false] {
            let gate = Gate()
            let storage = TestStorage(token: token(), readGate: gate)
            let provider = SyzygyAuthProvider(storage: storage)
            let newer = AuthToken(accessToken: "new")
            if signsOut { provider.signOut() } else { provider.authenticate(token: newer) }
            await gate.open()
            await provider.restore()
            await provider.restore()
            await provider.waitForPendingWrites()
            #expect(provider.state == (signsOut ? .unauthenticated : .authenticated(token: newer)))
            #expect(storage.storedToken == (signsOut ? nil : newer))
        }
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("A failed restore read is retried by the next restore()")
    func failedRestoreRetries() async {
        let storage = TestStorage(token: token())
        storage.failReads.mutate { $0 = true }
        let provider = SyzygyAuthProvider(storage: storage)
        await provider.restore()
        #expect(provider.state == .unauthenticated)
        storage.failReads.mutate { $0 = false }
        await provider.restore()
        #expect(provider.state.isAuthenticated)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Writes keep call order and a failed write keeps the in-memory state")
    func writeOrderAndFailure() async {
        let storage = TestStorage()
        let provider = SyzygyAuthProvider(storage: storage)
        for index in 0..<20 {
            provider.authenticate(token: AuthToken(accessToken: "t\(index)"))
        }
        await provider.waitForPendingWrites()
        #expect(storage.storedToken?.accessToken == "t19")
        storage.failWrites.mutate { $0 = true }
        provider.authenticate(token: AuthToken(accessToken: "unsaved"))
        await provider.waitForPendingWrites()
        #expect(provider.state.token?.accessToken == "unsaved")
        #expect(storage.storedToken?.accessToken == "t19")
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("statePublisher emits each change and signOut() twice is harmless")
    func statePublisher() async {
        let provider = SyzygyAuthProvider(storage: TestStorage())
        await provider.restore()
        var states: [AuthState] = []
        let cancellable = provider.statePublisher.sink { states.append($0) }
        let first = AuthToken(accessToken: "tok")
        provider.authenticate(token: first)
        provider.signOut()
        provider.signOut()
        #expect(states == [.unauthenticated, .authenticated(token: first), .unauthenticated, .unauthenticated])
        cancellable.cancel()
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Biometrics use the injected authenticator; unavailable means false")
    func biometrics() async {
        for (available, result) in [(false, true), (true, false), (true, true)] {
            let provider = SyzygyAuthProvider(
                storage: TestStorage(),
                biometricAuthenticator: FakeBiometrics(available: available, result: result)
            )
            #expect(provider.canUseBiometric() == available)
            #expect(await provider.authenticateWithBiometric(reason: "why") == (available && result))
        }
    }

    @Test("jwt-base64url: exp is read with and without padding")
    func jwtBase64URL() {
        let payload = Data(#"{"exp":2000000000,"n":"??>"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        for encoded in [payload, payload.replacingOccurrences(of: "=", with: "")] {
            let date = SyzygyAuthProvider.expiryDate(from: "h.\(encoded).s")
            #expect(date == Date(timeIntervalSince1970: 2_000_000_000))
        }
        #expect(SyzygyAuthProvider.expiryDate(from: "not.a.jwt.at.all") == nil)
    }
}
