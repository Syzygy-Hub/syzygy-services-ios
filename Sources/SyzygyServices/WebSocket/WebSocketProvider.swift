import Foundation
import SyzygyFoundation

// MARK: - URLSessionWebSocketProvider

/// A `SyzygyFoundation.WebSocketProvider` backed by `URLSessionWebSocketTask`.
///
/// - `connect(to:)` returns once the socket is open and throws if the handshake fails.
/// - An unexpected drop reconnects up to `maxReconnectAttempts` times with back-off.
/// - `disconnect()` stops reconnecting. Message streams stay open until `dispose()`.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public actor URLSessionWebSocketProvider: SyzygyFoundation.WebSocketProvider {

    /// Supplies handshake headers; called once for every connection attempt.
    public typealias HeaderProvider = @Sendable () async throws -> [String: String]

    private let session: URLSession
    private let maxReconnectAttempts: Int
    private let clock: any BackoffClock
    private let headers: HeaderProvider
    private let heartbeatInterval: TimeInterval
    private let connectTimeout: TimeInterval

    private var state: WebSocketConnectionState = .disconnected
    private var socket: URLSessionWebSocketTask?
    /// Changes whenever the current socket is replaced or closed; older events are ignored.
    private var generation = 0
    private var opening: (url: URL, id: Int, task: Task<Void, any Error>)?
    private var openingCount = 0
    /// The socket generation that failed before it was reported as connected.
    private var deadGeneration: Int?
    private var currentURL: URL?
    private var receiveTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var messageContinuations: [UUID: AsyncStream<WebSocketMessage>.Continuation] = [:]
    private var stateContinuations: [UUID: AsyncStream<WebSocketConnectionState>.Continuation] = [:]
    private var isDisposed = false

    /// Initialises the provider with fixed handshake headers.
    /// - Parameters:
    ///   - session: Your own session if you need pinning. It is never invalidated.
    ///   - maxReconnectAttempts: Reconnect attempts after an unexpected drop (default 3).
    ///   - clock: Back-off clock for reconnect delays.
    ///   - headers: Headers sent with every handshake.
    ///   - heartbeatInterval: Seconds between pings (default 30; 0 disables). A ping still
    ///     unanswered at the next one counts as a drop.
    ///   - connectTimeout: Seconds allowed for the handshake (default 30).
    public init(
        session: URLSession = .shared,
        maxReconnectAttempts: Int = 3,
        clock: any BackoffClock = TaskBackoffClock(),
        headers: [String: String] = [:],
        heartbeatInterval: TimeInterval = 30,
        connectTimeout: TimeInterval = 30
    ) {
        self.init(
            session: session, maxReconnectAttempts: maxReconnectAttempts, clock: clock,
            headerProvider: { headers }, heartbeatInterval: heartbeatInterval, connectTimeout: connectTimeout
        )
    }

    /// Initialises the provider with headers supplied per connection attempt.
    public init(
        session: URLSession = .shared,
        maxReconnectAttempts: Int = 3,
        clock: any BackoffClock = TaskBackoffClock(),
        headerProvider: @escaping HeaderProvider,
        heartbeatInterval: TimeInterval = 30,
        connectTimeout: TimeInterval = 30
    ) {
        self.session = session
        self.maxReconnectAttempts = max(0, maxReconnectAttempts)
        self.clock = clock
        self.headers = headerProvider
        self.heartbeatInterval = heartbeatInterval
        self.connectTimeout = connectTimeout > 0 ? connectTimeout : 30
    }

    // MARK: - WebSocketProvider

    public var connectionState: WebSocketConnectionState { state }

    public func connectionStates() -> AsyncStream<WebSocketConnectionState> {
        var continuation: AsyncStream<WebSocketConnectionState>.Continuation!
        let stream = AsyncStream<WebSocketConnectionState> { continuation = $0 }
        continuation.yield(state)
        guard !isDisposed else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        stateContinuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeStateContinuation(id) }
        }
        return stream
    }

    /// Connects, replacing any connection to another URL. Calls for the same URL share one attempt.
    public func connect(to url: URL) async throws {
        guard !isDisposed else { throw WebSocketError.notConnected }
        if currentURL == url, state == .connected { return }

        let attempt: (url: URL, id: Int, task: Task<Void, any Error>)
        if let running = opening, running.url == url {
            attempt = running
        } else {
            closeSocket()
            currentURL = url
            setState(.connecting)
            openingCount += 1
            let started = generation
            let task = Task { try await self.open(url, generation: started) }
            attempt = (url, openingCount, task)
            opening = attempt
        }

        do {
            try await withTaskCancellationHandler {
                try await attempt.task.value
            } onCancel: {
                attempt.task.cancel()
            }
        } catch {
            if opening?.id == attempt.id {
                closeSocket()
                currentURL = nil
                setState(.disconnected)
            }
            // Replaced by `disconnect()` or another `connect(to:)`, not cancelled by the caller.
            if error is CancellationError, !Task.isCancelled { throw WebSocketError.notConnected }
            throw error
        }
    }

    public func disconnect() {
        currentURL = nil
        closeSocket()
        setState(.disconnected)
    }

    public func send(text: String) async throws {
        try await send(.string(text))
    }

    public func send(data: Data) async throws {
        try await send(.data(data))
    }

    public func messages() -> AsyncStream<WebSocketMessage> {
        var continuation: AsyncStream<WebSocketMessage>.Continuation!
        let stream = AsyncStream<WebSocketMessage> { continuation = $0 }
        guard !isDisposed else {
            continuation.finish()
            return stream
        }
        let id = UUID()
        messageContinuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeMessageContinuation(id) }
        }
        return stream
    }

    /// Disconnects and finishes all streams. The session is left untouched.
    public func dispose() {
        guard !isDisposed else { return }
        disconnect()
        isDisposed = true
        messageContinuations.values.forEach { $0.finish() }
        messageContinuations.removeAll()
        stateContinuations.values.forEach { $0.finish() }
        stateContinuations.removeAll()
    }

    // MARK: - Private

    private func send(_ message: URLSessionWebSocketTask.Message) async throws {
        guard let socket, state == .connected else { throw WebSocketError.notConnected }
        try await socket.send(message)
    }

    /// Opens one socket and waits for the handshake. Throws if superseded meanwhile.
    private func open(_ url: URL, generation started: Int) async throws {
        var request = URLRequest(url: url, timeoutInterval: connectTimeout)
        for (key, value) in try await headers() {
            request.setValue(value, forHTTPHeaderField: key)
        }
        try Task.checkCancellation()
        guard generation == started else { throw WebSocketError.notConnected }

        let candidate = session.webSocketTask(with: request)
        socket = candidate
        let gate = OpenGate()
        candidate.resume()
        receiveTask = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let message = try await candidate.receive()
                    gate.resolve(nil)
                    await self?.received(message, generation: started)
                }
            } catch {
                gate.resolve(error)
                await self?.dropped(generation: started)
            }
        }
        // A pong is only possible once the handshake has succeeded.
        candidate.sendPing { gate.resolve($0) }

        do {
            try await gate.wait(timeout: connectTimeout)
        } catch {
            candidate.cancel(with: .goingAway, reason: nil)
            if Task.isCancelled { throw CancellationError() }
            guard generation == started else { throw WebSocketError.notConnected }
            throw NetworkServiceError(
                code: (error as? URLError)?.code == .timedOut ? .timeout : .networkUnavailable,
                message: "WebSocket handshake failed",
                underlyingError: error
            )
        }
        try Task.checkCancellation()
        guard generation == started else { throw WebSocketError.notConnected }
        guard deadGeneration != started else {
            throw NetworkServiceError(code: .networkUnavailable, message: "WebSocket closed while connecting")
        }
        opening = nil
        setState(.connected)
        startHeartbeat(candidate, generation: started)
    }

    private func closeSocket() {
        generation += 1
        opening?.task.cancel()
        opening = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    private func received(_ message: URLSessionWebSocketTask.Message, generation source: Int) {
        guard source == generation else { return }
        let value: WebSocketMessage
        switch message {
        case .string(let text): value = .text(text)
        case .data(let data): value = .data(data)
        @unknown default: return
        }
        messageContinuations.values.forEach { $0.yield(value) }
    }

    /// Handles an unexpected end of an open socket. Failed attempts are handled by their caller.
    private func dropped(generation source: Int) {
        guard source == generation else { return }
        guard state == .connected, let url = currentURL else {
            deadGeneration = source
            return
        }
        closeSocket()
        setState(.connecting)
        reconnectTask = Task { [weak self] in
            await self?.reconnect(to: url)
        }
    }

    private func reconnect(to url: URL) async {
        // `disconnect()`, `connect(to:)` and `dispose()` cancel this task.
        for attempt in 0..<maxReconnectAttempts {
            do {
                try await clock.sleep(nanoseconds: Backoff.nanoseconds(attempt: attempt))
            } catch {
                break
            }
            guard !Task.isCancelled else { return }
            generation += 1
            do {
                try await open(url, generation: generation)
                return
            } catch {
                guard !Task.isCancelled else { return }
                receiveTask?.cancel()
                socket = nil
            }
        }
        guard !Task.isCancelled else { return }
        reconnectTask = nil
        closeSocket()
        currentURL = nil
        setState(.disconnected)
    }

    private func startHeartbeat(_ task: URLSessionWebSocketTask, generation source: Int) {
        guard heartbeatInterval > 0, heartbeatInterval.isFinite else { return }
        let interval = UInt64(min(heartbeatInterval, 86_400) * 1_000_000_000)
        heartbeatTask = Task { [weak self] in
            let pong = PongFlag()
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: interval)
                } catch {
                    return
                }
                guard pong.consume() else {
                    await self?.dropped(generation: source)
                    return
                }
                task.sendPing { error in
                    if error == nil { pong.set() }
                }
            }
        }
    }

    private func setState(_ newState: WebSocketConnectionState) {
        guard state != newState else { return }
        state = newState
        stateContinuations.values.forEach { $0.yield(newState) }
    }

    private func removeMessageContinuation(_ id: UUID) {
        messageContinuations[id] = nil
    }

    private func removeStateContinuation(_ id: UUID) {
        stateContinuations[id] = nil
    }
}

// MARK: - Helpers

/// A one-shot result for the handshake; later resolutions are ignored.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
private final class OpenGate: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Void, any Error>?
    private var continuation: CheckedContinuation<Void, any Error>?

    func resolve(_ error: (any Error)?) {
        let waiting = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
            guard result == nil else { return nil }
            result = error.map { .failure($0) } ?? .success(())
            defer { continuation = nil }
            return continuation
        }
        if let error { waiting?.resume(throwing: error) } else { waiting?.resume() }
    }

    func wait(timeout: TimeInterval) async throws {
        let deadline = DispatchWorkItem { [weak self] in self?.resolve(URLError(.timedOut)) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer { deadline.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiting: CheckedContinuation<Void, any Error>) in
                let ready = lock.withLock { () -> Result<Void, any Error>? in
                    if result == nil { continuation = waiting }
                    return result
                }
                if let ready { waiting.resume(with: ready) }
            }
        } onCancel: {
            self.resolve(CancellationError())
        }
    }
}

/// Whether the last heartbeat ping was answered.
private final class PongFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var answered = true

    func set() {
        lock.withLock { answered = true }
    }

    func consume() -> Bool {
        lock.withLock {
            defer { answered = false }
            return answered
        }
    }
}
