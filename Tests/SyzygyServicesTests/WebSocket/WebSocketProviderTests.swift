import Testing
import Foundation
@testable import SyzygyServices
import SyzygyServicesTesting
import SyzygyFoundation

@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
private func makeSocket(heartbeat: TimeInterval = 30) -> URLSessionWebSocketProvider {
    URLSessionWebSocketProvider(clock: MockBackoffClock(), heartbeatInterval: heartbeat, connectTimeout: 3)
}

@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
private func record(_ states: AsyncStream<WebSocketConnectionState>) -> Locked<[WebSocketConnectionState]> {
    let log = Locked<[WebSocketConnectionState]>([])
    Task {
        for await state in states { log.mutate { $0.append(state) } }
    }
    return log
}

@Suite("WebSocketProvider", .serialized)
struct WebSocketProviderTests {

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("connect() completes when open; text and binary round-trip")
    func roundTrip() async throws {
        let server = try await LocalWebSocketServer()
        defer { server.stop() }
        let socket = makeSocket()
        var messages = await socket.messages().makeAsyncIterator()
        try await socket.connect(to: server.url)
        #expect(await socket.connectionState == .connected)
        try await socket.send(text: "hi")
        #expect(await messages.next() == .text("hi"))
        try await socket.send(data: Data([1, 2]))
        #expect(await messages.next() == .data(Data([1, 2])))
        await socket.dispose()
        #expect(await messages.next() == nil)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("connect() throws when the handshake is rejected or nothing listens")
    func handshakeFailure() async throws {
        let server = try await LocalHTTPServer { _, _ in .respond(status: 403) }
        defer { server.stop() }
        let silent = try await LocalHTTPServer { _, _ in .hang }
        defer { silent.stop() }
        for target in [server.url, silent.url, "http://127.0.0.1:1"] {
            let socket = URLSessionWebSocketProvider(clock: MockBackoffClock(), connectTimeout: 0.5)
            let url = try #require(URL(string: target.replacingOccurrences(of: "http://", with: "ws://")))
            await #expect(throws: NetworkServiceError.self) { try await socket.connect(to: url) }
            #expect(await socket.connectionState == .disconnected)
        }
        #expect(server.requests.count == 1)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("ws-disconnect: stays disconnected, never reconnects, streams stay open")
    func disconnect() async throws {
        let server = try await LocalWebSocketServer()
        defer { server.stop() }
        let socket = makeSocket()
        var messages = await socket.messages().makeAsyncIterator()
        try await socket.connect(to: server.url)
        await socket.disconnect()
        await socket.disconnect()
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(await socket.connectionState == .disconnected)
        #expect(server.accepted == 1)
        await #expect(throws: WebSocketError.self) { try await socket.send(text: "x") }
        try await socket.connect(to: server.url)
        try await socket.send(text: "again")
        #expect(await messages.next() == .text("again"))
        await socket.dispose()
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("An unexpected drop reconnects; the attempt counter resets after each success")
    func reconnects() async throws {
        let server = try await LocalWebSocketServer()
        defer { server.stop() }
        let socket = makeSocket()
        let states = record(await socket.connectionStates())
        try await socket.connect(to: server.url)
        for round in 2...6 {
            server.dropAll()
            #expect(await eventually { server.accepted == round })
            #expect(await eventually { await socket.connectionState == .connected })
        }
        #expect(await eventually { states.value.count == 13 })
        #expect(Array(states.value.prefix(5))
            == [.disconnected, .connecting, .connected, .connecting, .connected])
        await socket.dispose()
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Gives up after three failed reconnects and ends disconnected")
    func givesUp() async throws {
        let server = try await LocalWebSocketServer()
        let clock = MockBackoffClock()
        let socket = URLSessionWebSocketProvider(clock: clock, connectTimeout: 1)
        try await socket.connect(to: server.url)
        server.stop()
        #expect(await eventually { await socket.connectionState == .disconnected })
        #expect(clock.recordedDelays.count == 3)
        #expect(clock.recordedDelays.enumerated().allSatisfy { $0.element <= 500_000_000 << UInt64($0.offset) })
        await socket.dispose()
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Concurrent connect() calls open one socket")
    func concurrentConnect() async throws {
        let server = try await LocalWebSocketServer()
        defer { server.stop() }
        let socket = makeSocket()
        let url = server.url
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 { group.addTask { try await socket.connect(to: url) } }
            try await group.waitForAll()
        }
        try await socket.connect(to: url)
        #expect(server.accepted == 1)
        await socket.dispose()
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("A connection to another URL replaces the old one and ignores its events")
    func replacesSocket() async throws {
        let first = try await LocalWebSocketServer()
        defer { first.stop() }
        let second = try await LocalWebSocketServer()
        defer { second.stop() }
        let socket = makeSocket()
        try await socket.connect(to: first.url)
        try await socket.connect(to: second.url)
        first.dropAll()
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(await socket.connectionState == .connected)
        #expect(first.accepted == 1 && second.accepted == 1)
        await socket.dispose()
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("disconnect() and cancellation end a pending connect()")
    func interruptedConnect() async throws {
        let silent = try await LocalHTTPServer { _, _ in .hang }
        defer { silent.stop() }
        let url = try #require(URL(string: silent.url.replacingOccurrences(of: "http://", with: "ws://")))
        for cancels in [false, true] {
            let socket = makeSocket()
            let before = silent.requests.count
            let pending = Task { try await socket.connect(to: url) }
            #expect(await eventually { silent.requests.count == before + 1 })
            if cancels { pending.cancel() } else { await socket.disconnect() }
            await #expect(throws: (any Error).self) { try await pending.value }
            #expect(await socket.connectionState == .disconnected)
        }
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("The header provider is called for every attempt")
    func handshakeHeaders() async throws {
        let server = try await LocalWebSocketServer()
        defer { server.stop() }
        let calls = Locked(0)
        let socket = URLSessionWebSocketProvider(clock: MockBackoffClock(), headerProvider: {
            let number = calls.mutate { value -> Int in
                value += 1
                return value
            }
            return ["X-Attempt": "\(number)"]
        })
        try await socket.connect(to: server.url)
        server.dropAll()
        #expect(await eventually { server.accepted == 2 })
        #expect(server.handshakeHeaders.value.compactMap { $0["x-attempt"] } == ["1", "2"])
        await socket.dispose()
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Heartbeat pings keep a healthy connection open")
    func heartbeat() async throws {
        let server = try await LocalWebSocketServer()
        defer { server.stop() }
        let socket = makeSocket(heartbeat: 0.1)
        try await socket.connect(to: server.url)
        try await Task.sleep(nanoseconds: 500_000_000)
        #expect(await socket.connectionState == .connected)
        #expect(server.accepted == 1)
        await socket.dispose()
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("After dispose(): connect and send throw, and the app's session is not invalidated")
    func dispose() async throws {
        let server = try await LocalWebSocketServer()
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        let socket = URLSessionWebSocketProvider(session: session)
        await socket.dispose()
        await socket.dispose()
        await #expect(throws: WebSocketError.self) { try await socket.connect(to: server.url) }
        await #expect(throws: WebSocketError.self) { try await socket.send(data: Data()) }
        let other = URLSessionWebSocketProvider(session: session)
        try await other.connect(to: server.url)
        await other.dispose()
    }
}
