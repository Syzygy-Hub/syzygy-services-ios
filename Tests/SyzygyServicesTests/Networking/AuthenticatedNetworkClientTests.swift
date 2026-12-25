import Testing
import Foundation
@testable import SyzygyServices
import SyzygyFoundation

@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
private func signedIn(expired: Bool = false, endpoint: FakeClient) async -> SyzygyAuthProvider {
    let provider = SyzygyAuthProvider(
        storage: TestStorage(),
        refreshConfig: TokenRefreshConfig(endpoint: "https://id.example.com/token"),
        networkClient: endpoint
    )
    await provider.restore()
    let offset: Int64 = expired ? -60_000 : 3_600_000
    provider.authenticate(token: AuthToken(
        accessToken: "a1", refreshToken: "r1",
        expiresAt: SyzygyTimestamp(millisecondsSinceEpoch: SyzygyTimestamp.now().millisecondsSinceEpoch + offset)
    ))
    return provider
}

@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
private func tokenEndpoint() -> FakeClient {
    FakeClient { _, number in FakeClient.ok(#"{"access_token":"a\#(number + 1)"}"#) }
}

private func get(_ url: String = "https://api.example.com/x", headers: [String: String] = [:]) -> NetworkRequest {
    NetworkRequest(url: url, method: .get, headers: headers)
}

@Suite("AuthenticatedNetworkClient")
struct AuthenticatedNetworkClientTests {

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("authz-allowed, authz-other, authz-http, authz-wildcard, authz-suffix: only allowed https hosts", arguments: [
        ("https://api.example.com/x", "api.example.com", true),
        ("https://API.Example.com:8443/x", "api.example.com", true),
        ("https://evil.test/x", "api.example.com", false),
        ("http://api.example.com/x", "api.example.com", false),
        ("https://example.com/x", "*.example.com", false),
        ("https://badexample.com/x", "*.example.com", false),
        ("https://a.b.example.com/x", "*.example.com", true),
        ("https://api.example.com@evil.test/x", "api.example.com", false),
        ("https://api.example.com.evil.test/x", "api.example.com", false),
        ("not a url", "api.example.com", false)
    ])
    func allowList(url: String, allowed: String, authorised: Bool) async throws {
        let base = FakeClient { _, _ in FakeClient.ok() }
        let auth = await signedIn(endpoint: tokenEndpoint())
        let client = AuthenticatedNetworkClient(base: base, auth: auth, allowedHosts: [allowed])
        _ = try await client.execute(get(url))
        #expect(base.requests.first?.headers["Authorization"] == (authorised ? "Bearer a1" : nil))
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("A caller's Authorization header is kept and its 401 does not refresh")
    func callerHeaderKept() async {
        let endpoint = tokenEndpoint()
        let base = FakeClient { _, _ in throw FakeClient.error(401) }
        let client = AuthenticatedNetworkClient(
            base: base, auth: await signedIn(endpoint: endpoint), allowedHosts: ["api.example.com"]
        )
        await #expect(throws: NetworkServiceError.self) {
            _ = try await client.execute(get(headers: ["authorization": "Basic x"]))
        }
        #expect(base.requests.map(\.headers) == [["authorization": "Basic x"]])
        #expect(endpoint.requests.isEmpty)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("authz-401: one refresh, one resend for any method, second 401 thrown")
    func retriesOnceOn401() async {
        let endpoint = tokenEndpoint()
        let base = FakeClient { _, _ in throw FakeClient.error(401) }
        let client = AuthenticatedNetworkClient(
            base: base, auth: await signedIn(endpoint: endpoint), allowedHosts: ["api.example.com"]
        )
        var request = get()
        request.method = .post
        await #expect(throws: NetworkServiceError.self) { _ = try await client.execute(request) }
        #expect(base.requests.compactMap { $0.headers["Authorization"] } == ["Bearer a1", "Bearer a2"])
        #expect(endpoint.requests.count == 1)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("A 401 response from a custom base client is handled like a thrown one")
    func handles401Response() async throws {
        let base = FakeClient { _, number in
            number == 1 ? NetworkResponse(statusCode: 401, data: Data(), headers: [:]) : FakeClient.ok()
        }
        let client = AuthenticatedNetworkClient(
            base: base, auth: await signedIn(endpoint: tokenEndpoint()), allowedHosts: ["api.example.com"]
        )
        #expect(try await client.execute(get()).statusCode == 200)
        #expect(base.requests.last?.headers["Authorization"] == "Bearer a2")
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("A token that already changed is used without another refresh")
    func usesNewerToken() async throws {
        let endpoint = tokenEndpoint()
        let auth = await signedIn(endpoint: endpoint)
        let base = FakeClient { _, number in
            guard number == 1 else { return FakeClient.ok() }
            auth.authenticate(token: AuthToken(accessToken: "other", refreshToken: "r2"))
            throw FakeClient.error(401)
        }
        let client = AuthenticatedNetworkClient(base: base, auth: auth, allowedHosts: ["api.example.com"])
        _ = try await client.execute(get())
        #expect(base.requests.last?.headers["Authorization"] == "Bearer other")
        #expect(endpoint.requests.isEmpty)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("An expired token is refreshed before sending")
    func refreshesExpiredFirst() async throws {
        let base = FakeClient { _, _ in FakeClient.ok() }
        let auth = await signedIn(expired: true, endpoint: tokenEndpoint())
        let client = AuthenticatedNetworkClient(base: base, auth: auth, allowedHosts: ["api.example.com"])
        _ = try await client.execute(get())
        #expect(base.requests.map { $0.headers["Authorization"] } == ["Bearer a2"])
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("When the refresh fails the original 401 is thrown")
    func refreshFailureThrowsOriginal() async {
        for expired in [false, true] {
            let endpoint = FakeClient { _, _ in throw FakeClient.error(503) }
            let base = FakeClient { _, _ in throw FakeClient.error(401) }
            let client = AuthenticatedNetworkClient(
                base: base, auth: await signedIn(expired: expired, endpoint: endpoint),
                allowedHosts: ["api.example.com"]
            )
            do {
                _ = try await client.execute(get())
                Issue.record("Expected a 401")
            } catch {
                #expect((error as? NetworkServiceError)?.statusCode == 401)
            }
            #expect(base.requests.count == 1)
            #expect(endpoint.requests.count == 1)
        }
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("dispose() stops the wrapper but not the app's base client")
    func dispose() async {
        let base = FakeClient { _, _ in FakeClient.ok() }
        let client = AuthenticatedNetworkClient(
            base: base, auth: await signedIn(endpoint: tokenEndpoint()), allowedHosts: []
        )
        client.dispose()
        await #expect(throws: NetworkServiceError.self) { _ = try await client.execute(get()) }
        #expect(!base.disposed.value)
    }
}
