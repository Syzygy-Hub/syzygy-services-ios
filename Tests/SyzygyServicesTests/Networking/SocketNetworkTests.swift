import Testing
import Foundation
@testable import SyzygyServices
import SyzygyServicesTesting
import SyzygyFoundation

@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
private func client(maxRetries: Int = 3, clock: MockBackoffClock = MockBackoffClock()) -> URLSessionNetworkClient {
    URLSessionNetworkClient(
        session: URLSession(configuration: .ephemeral), maxRetries: maxRetries, clock: clock
    )
}

@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
private func failure(_ operation: () async throws -> NetworkResponse) async -> NetworkServiceError? {
    do {
        _ = try await operation()
        return nil
    } catch {
        return error as? NetworkServiceError
    }
}

@Suite("Networking over real sockets", .serialized)
struct SocketNetworkTests {

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("retry-get, retry-post, retry-post-key, retry-zero: attempts depend on method, key and maxRetries", arguments: [
        (NetworkMethod.get, false, 3, 4), (.head, false, 1, 2), (.put, false, 1, 2), (.delete, false, 1, 2),
        (.post, false, 3, 1), (.patch, false, 3, 1), (.post, true, 1, 2), (.get, false, 0, 1)
    ])
    func retryAttempts(method: NetworkMethod, key: Bool, maxRetries: Int, attempts: Int) async throws {
        let server = try await LocalHTTPServer { _, _ in .respond(status: 503) }
        defer { server.stop() }
        let request = NetworkRequest(
            url: server.url, method: method, headers: key ? ["idempotency-key": "k"] : [:]
        )
        let error = await failure { try await client(maxRetries: maxRetries).execute(request) }
        #expect(error?.code.rawValue == "server_error_503")
        #expect(server.requests.count == attempts)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("http-422, retry-501: a final non-2xx throws with its code, status, headers and body", arguments: [
        (401, "unauthenticated"), (403, "forbidden"), (404, "not_found"), (422, "client_error_422"),
        (501, "server_error_501"), (304, "redirect_304")
    ])
    func errorMapping(status: Int, code: String) async throws {
        let server = try await LocalHTTPServer { _, _ in
            .respond(status: status, headers: ["X-Reason": "why"], body: status == 304 ? "" : "secret-body")
        }
        defer { server.stop() }
        let request = NetworkRequest(url: server.url + "/p?token=abc", method: .get)
        let error = await failure { try await client().execute(request) }
        #expect(error?.code.rawValue == code)
        #expect(error?.statusCode == status)
        #expect(error?.message == "HTTP \(status)")
        #expect(error?.headers["X-Reason"] == "why")
        #expect(error?.body == Data((status == 304 ? "" : "secret-body").utf8))
        #expect(!"\(String(describing: error))".contains("secret-body"))
        #expect(server.requests.count == 1)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("A numeric Retry-After is used, capped at 8 seconds")
    func retryAfter() async throws {
        let server = try await LocalHTTPServer { _, number in
            number == 3 ? .respond(status: 200)
                : .respond(status: 429, headers: ["Retry-After": number == 1 ? "2" : "120"])
        }
        defer { server.stop() }
        let clock = MockBackoffClock()
        let response = try await client(clock: clock).execute(NetworkRequest(url: server.url, method: .get))
        #expect(response.data.isEmpty)
        #expect(clock.recordedDelays == [2_000_000_000, 8_000_000_000])
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("timeoutSeconds covers a body that never finishes")
    func stalledBodyTimesOut() async throws {
        let server = try await LocalHTTPServer { _, _ in .stall }
        defer { server.stop() }
        let start = Date()
        let request = NetworkRequest(url: server.url, method: .get, timeoutSeconds: 0.5)
        let error = await failure { try await client(maxRetries: 1).execute(request) }
        #expect(error?.code == .timeout)
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(server.requests.count == 2)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Task cancellation throws CancellationError and is not retried")
    func cancellation() async throws {
        let server = try await LocalHTTPServer { _, _ in .hang }
        defer { server.stop() }
        let network = client()
        let pending = Task { try await network.execute(NetworkRequest(url: server.url, method: .get)) }
        #expect(await eventually { server.requests.count == 1 })
        pending.cancel()
        await #expect(throws: CancellationError.self) { _ = try await pending.value }
        #expect(server.requests.count == 1)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("dispose() cancels in-flight requests and leaves the app's session usable")
    func disposeInFlight() async throws {
        let server = try await LocalHTTPServer { _, number in number == 1 ? .hang : .respond(status: 200) }
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        let network = URLSessionNetworkClient(session: session)
        let request = NetworkRequest(url: server.url, method: .get)
        let pending = Task { await failure { try await network.execute(request) } }
        #expect(await eventually { server.requests.count == 1 })
        network.dispose()
        #expect(await pending.value?.code == .cancelled)
        #expect(await failure { try await network.execute(request) }?.code == .cancelled)
        #expect(try await URLSessionNetworkClient(session: session).execute(request).statusCode == 200)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Authorization is dropped on a redirect to another origin and kept on the same one")
    func redirects() async throws {
        let other = try await LocalHTTPServer { _, _ in .respond(status: 200) }
        defer { other.stop() }
        let target = other.url
        let server = try await LocalHTTPServer { request, _ in
            switch request.path {
            case "/away": return .respond(status: 302, headers: ["Location": target])
            case "/here": return .respond(status: 302, headers: ["Location": "/done"])
            default: return .respond(status: 200)
            }
        }
        defer { server.stop() }
        let headers = ["Authorization": "Bearer secret"]
        _ = try await client().execute(NetworkRequest(url: server.url + "/away", method: .get, headers: headers))
        #expect(other.requests.count == 1)
        #expect(other.requests.first?.headers["authorization"] == nil)
        _ = try await client().execute(NetworkRequest(url: server.url + "/here", method: .get, headers: headers))
        #expect(server.requests.last?.headers["authorization"] == "Bearer secret")
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Every sensitive header is dropped on a redirect to another origin")
    func redirectDropsSensitiveHeaders() async throws {
        let other = try await LocalHTTPServer { _, _ in .respond(status: 200) }
        defer { other.stop() }
        let target = other.url
        let server = try await LocalHTTPServer { request, _ in
            switch request.path {
            case "/away": return .respond(status: 307, headers: ["Location": target])
            case "/here": return .respond(status: 307, headers: ["Location": "/done"])
            default: return .respond(status: 200)
            }
        }
        defer { server.stop() }
        let secret = ["Cookie": "c", "X-Api-Key": "k", "X-Auth-Token": "t", "Session-Id": "s", "api_key": "a"]
        let headers = secret.merging(["X-Trace": "keep"]) { _, new in new }
        _ = try await client().execute(NetworkRequest(url: server.url + "/away", method: .get, headers: headers))
        let sent = try #require(other.requests.first).headers
        for name in secret.keys {
            #expect(sent[name.lowercased()] == nil, "\(name)")
        }
        #expect(sent["x-trace"] == "keep")
        _ = try await client().execute(NetworkRequest(url: server.url + "/here", method: .get, headers: headers))
        for (name, value) in secret {
            #expect(server.requests.last?.headers[name.lowercased()] == value, "\(name)")
        }
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("The default refresh client sends the documented bytes")
    func refreshRequestOnTheWire() async throws {
        let server = try await LocalHTTPServer { _, _ in .respond(status: 200, body: #"{"access_token":"a2"}"#) }
        defer { server.stop() }
        let provider = SyzygyAuthProvider(
            storage: TestStorage(),
            refreshConfig: TokenRefreshConfig(endpoint: server.url + "/token", clientId: "app")
        )
        await provider.restore()
        provider.authenticate(token: AuthToken(accessToken: "a1", refreshToken: "r1"))
        try await provider.refresh()
        let request = try #require(server.requests.first)
        #expect(request.method == "POST")
        #expect(request.path == "/token")
        #expect(request.headers["content-type"] == "application/x-www-form-urlencoded")
        #expect(request.headers["authorization"] == nil)
        #expect(String(decoding: request.body, as: UTF8.self)
            == "grant_type=refresh_token&refresh_token=r1&client_id=app")
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("The refresh POST never follows a redirect and keeps the token", arguments: [302, 307, 308])
    func refreshRefusesRedirects(status: Int) async throws {
        let other = try await LocalHTTPServer { _, _ in .respond(status: 200, body: #"{"access_token":"stolen"}"#) }
        defer { other.stop() }
        let target = other.url
        let server = try await LocalHTTPServer { _, _ in .respond(status: status, headers: ["Location": target]) }
        defer { server.stop() }
        let plain = URLSessionNetworkClient(session: URLSession(configuration: .ephemeral))
        let wrapped = AuthenticatedNetworkClient(
            base: plain, auth: SyzygyAuthProvider(storage: TestStorage()), allowedHosts: []
        )
        for network: any NetworkClientProtocol in [plain, wrapped] {
            let storage = TestStorage()
            let provider = SyzygyAuthProvider(
                storage: storage,
                refreshConfig: TokenRefreshConfig(endpoint: server.url),
                networkClient: network
            )
            await provider.restore()
            let token = AuthToken(accessToken: "a1", refreshToken: "r1")
            provider.authenticate(token: token)
            let error = await failure {
                _ = try await provider.refresh()
                return NetworkResponse(statusCode: 200, data: Data(), headers: [:])
            }
            await provider.waitForPendingWrites()
            #expect(error?.code.rawValue == "redirect_\(status)")
            #expect(provider.state == .authenticated(token: token))
            #expect(storage.storedToken == token)
        }
        #expect(server.requests.count == 2)
        #expect(other.requests.isEmpty)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Logs redact headers and URL secrets and never include bodies")
    func logRedaction() async throws {
        let server = try await LocalHTTPServer { _, _ in .respond(status: 400, body: "server-secret") }
        defer { server.stop() }
        let logger = MockLogger()
        let network = URLSessionNetworkClient(session: URLSession(configuration: .ephemeral), logger: logger)
        var request = NetworkRequest(
            url: server.url + "/x?page=2&access_token=q-secret#id_token=f-secret", method: .post,
            headers: ["X-API-Key": "h-secret", "Set-Cookie": "c-secret"]
        )
        request.body = Data("request-secret".utf8)
        _ = await failure { try await network.execute(request) }
        let text = logger.entries.map { "\($0.message) \($0.metadata) \(String(describing: $0.error))" }.joined()
        #expect(text.contains("page=2"))
        #expect(!text.contains("-secret"), "\(text)")
    }
}
