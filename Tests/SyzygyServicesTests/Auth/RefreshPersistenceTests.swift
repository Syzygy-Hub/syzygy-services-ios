import Testing
import Foundation
@testable import SyzygyServices
import SyzygyFoundation

/// Storage whose writes and removals wait until the test lets them through.
private final class SlowStorage: SyzygyFoundation.StorageProvider, @unchecked Sendable {
    let inner = TestStorage()
    let gate = Gate()
    let held = Locked(false)
    let started = Locked(0)

    func get<T: Codable & Sendable>(_ key: StorageKey<T>) async throws -> T? { try await inner.get(key) }

    func set<T: Codable & Sendable>(_ value: T, for key: StorageKey<T>) async throws {
        await hold()
        try await inner.set(value, for: key)
    }

    func remove<T: Codable & Sendable>(_ key: StorageKey<T>) async throws {
        await hold()
        try await inner.remove(key)
    }

    func clear() async throws { try await inner.clear() }

    private func hold() async {
        guard held.value else { return }
        started.mutate { $0 += 1 }
        await gate.wait()
    }
}

private final class RecordingLogger: LoggerProtocol, @unchecked Sendable {
    let entries = Locked<[LogEntry]>([])
    func log(_ entry: LogEntry) { entries.mutate { $0.append(entry) } }
}

@Suite("Refreshed token persistence")
struct RefreshPersistenceTests {

    private static let body = #"{"access_token":"new-access","refresh_token":"new-refresh","expires_in":60}"#

    /// A signed-in provider whose next storage write is held.
    private func signedIn(
        status: Int = 200, logger: RecordingLogger? = nil
    ) async -> (SyzygyAuthProvider, SlowStorage) {
        let storage = SlowStorage()
        let auth = SyzygyAuthProvider(
            storage: storage,
            refreshConfig: TokenRefreshConfig(endpoint: "https://id.test/token"),
            networkClient: FakeClient { _, _ in
                if status != 200 { throw FakeClient.error(status) }
                return FakeClient.ok(Self.body)
            },
            logger: logger
        )
        await auth.restore()
        auth.authenticate(token: AuthToken(accessToken: "old-access", refreshToken: "old-refresh"))
        await auth.waitForPendingWrites()
        storage.held.mutate { $0 = true }
        return (auth, storage)
    }

    private func refreshing(_ auth: SyzygyAuthProvider) -> (Task<String, any Error>, Locked<Bool>) {
        let returned = Locked(false)
        let task = Task {
            defer { returned.mutate { $0 = true } }
            return try await auth.refresh().accessToken
        }
        return (task, returned)
    }

    @Test("refresh() returns only after the new token is written")
    func writtenBeforeReturn() async throws {
        let (auth, storage) = await signedIn()
        let (task, returned) = refreshing(auth)
        #expect(await eventually { storage.started.value == 1 })
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!returned.value)
        await storage.gate.open()
        #expect(try await task.value == "new-access")
        #expect(storage.inner.storedToken?.accessToken == "new-access")
    }

    @Test("A rejected refresh returns only after the old token is removed", arguments: [400, 401])
    func removedBeforeThrow(status: Int) async throws {
        let (auth, storage) = await signedIn(status: status)
        let (task, returned) = refreshing(auth)
        #expect(await eventually { storage.started.value == 1 })
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!returned.value)
        await storage.gate.open()
        await #expect(throws: NetworkServiceError.self) { _ = try await task.value }
        #expect(storage.inner.storedToken == nil)
    }

    @Test("signOut() during the write wins")
    func signOutDuringWrite() async throws {
        let (auth, storage) = await signedIn()
        let (task, _) = refreshing(auth)
        #expect(await eventually { storage.started.value == 1 })
        auth.signOut()
        await storage.gate.open()
        await #expect(throws: AuthProviderError.cancelled) { _ = try await task.value }
        await auth.waitForPendingWrites()
        #expect(auth.state == .unauthenticated)
        #expect(storage.inner.storedToken == nil)
    }

    @Test("A second refresh() while a rejected token is being removed joins the running one")
    func joinsDuringRemoval() async throws {
        let (auth, storage) = await signedIn(status: 401)
        let (first, _) = refreshing(auth)
        #expect(await eventually { storage.started.value == 1 })
        let (second, secondReturned) = refreshing(auth)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!secondReturned.value)
        await storage.gate.open()
        await #expect(throws: NetworkServiceError.self) { _ = try await first.value }
        await #expect(throws: NetworkServiceError.self) { _ = try await second.value }
    }

    @Test("A sign-in while a rejected token is being removed wins")
    func signInDuringRemoval() async throws {
        let (auth, storage) = await signedIn(status: 401)
        let (task, _) = refreshing(auth)
        #expect(await eventually { storage.started.value == 1 })
        auth.authenticate(token: AuthToken(accessToken: "newer", refreshToken: "newer-refresh"))
        storage.held.mutate { $0 = false }
        await storage.gate.open()
        #expect(try await task.value == "newer")
        await auth.waitForPendingWrites()
        #expect(storage.inner.storedToken?.accessToken == "newer")
    }

    @Test("refresh() after a new sign-in does not join the one for the old token")
    func newSignInStartsItsOwnRefresh() async throws {
        let gate = Gate()
        let sent = Locked<[String]>([])
        let auth = SyzygyAuthProvider(
            storage: TestStorage(),
            refreshConfig: TokenRefreshConfig(endpoint: "https://id.test/token"),
            networkClient: FakeClient { request, _ in
                let body = String(bytes: request.body ?? Data(), encoding: .utf8) ?? ""
                sent.mutate { $0.append(body) }
                if body.contains("old-refresh") { await gate.wait() }
                return FakeClient.ok(Self.body)
            }
        )
        await auth.restore()
        auth.authenticate(token: AuthToken(accessToken: "old-access", refreshToken: "old-refresh"))
        let (first, _) = refreshing(auth)
        #expect(await eventually { sent.value.count == 1 })
        auth.authenticate(token: AuthToken(accessToken: "newer", refreshToken: "newer-refresh"))
        #expect(try await auth.refresh().accessToken == "new-access")
        #expect(sent.value.count == 2)
        #expect(sent.value.last?.contains("newer-refresh") == true)
        await gate.open()
        _ = try await first.value
    }

    @Test("Sign-out then sign-in during a refresh returns the newer token")
    func signOutThenInDuringRefresh() async throws {
        let (auth, storage) = await signedIn()
        let (task, _) = refreshing(auth)
        #expect(await eventually { storage.started.value == 1 })
        auth.signOut()
        auth.authenticate(token: AuthToken(accessToken: "newer", refreshToken: "newer-refresh"))
        storage.held.mutate { $0 = false }
        await storage.gate.open()
        #expect(try await task.value == "newer")
    }

    @Test("A failed write is logged without values and the token is still returned")
    func failedWrite() async throws {
        let logger = RecordingLogger()
        let (auth, storage) = await signedIn(logger: logger)
        storage.held.mutate { $0 = false }
        storage.inner.failWrites.mutate { $0 = true }
        #expect(try await auth.refresh().accessToken == "new-access")
        #expect(logger.entries.value.map(\.message) == ["Storage write failed: save token"])
        let logged = logger.entries.value.map { "\($0.message) \($0.metadata)" }.joined()
        #expect(!logged.contains("new-"), "\(logged)")
    }
}
