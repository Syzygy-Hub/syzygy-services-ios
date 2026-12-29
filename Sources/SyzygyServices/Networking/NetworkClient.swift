import Foundation
import SyzygyFoundation

// MARK: - URLSessionNetworkClient

/// A URLSession-backed `NetworkClientProtocol` with interceptors and retry.
///
/// - Every final non-2xx response throws `NetworkServiceError`.
/// - Only `GET`, `HEAD`, `PUT`, `DELETE`, or a request with an `Idempotency-Key` header, is retried,
///   on transport errors, timeouts and statuses 408, 429, 500, 502, 503 and 504.
/// - `timeoutSeconds` limits each attempt as a whole, including reading the body.
/// - Cancelling the calling task throws `CancellationError` and is never retried.
/// - A redirect that leaves the original origin drops every sensitive header of the request:
///   `Authorization`, `Cookie`, `X-Api-Key` and the other redacted names.
/// - A token refresh by `SyzygyAuthProvider` never follows a redirect.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public actor URLSessionNetworkClient: NetworkClientProtocol {

    private let session: URLSession
    private let ownsSession: Bool
    private let interceptors: [any RequestInterceptor]
    private let maxRetries: Int
    private let clock: any BackoffClock
    private let logger: (any LoggerProtocol)?
    private let timeProvider: any TimeProvider
    private let inFlight = ExchangeRegistry()

    /// Initialises the client with an injected URLSession.
    ///
    /// The caller retains ownership of the session; `dispose()` will **not** invalidate it.
    /// - Parameters:
    ///   - session: The URLSession to use. Defaults to `.shared`. Pass your own for certificate pinning.
    ///   - interceptors: Request/response interceptors applied in order.
    ///   - maxRetries: Maximum retries after the first attempt (default 3; 0 disables retry).
    ///   - clock: Back-off clock used for retry delays.
    ///   - logger: Optional logger for diagnostics. Sensitive values are redacted; bodies are never logged.
    public init(
        session: URLSession = .shared,
        interceptors: [any RequestInterceptor] = [],
        maxRetries: Int = 3,
        clock: any BackoffClock = TaskBackoffClock(),
        logger: (any LoggerProtocol)? = nil
    ) {
        self.init(
            session: session, interceptors: interceptors, maxRetries: maxRetries,
            clock: clock, logger: logger, timeProvider: SystemTimeProvider()
        )
    }

    /// As `init(session:...)`, timing the durations in the logs with `timeProvider`.
    public init(
        session: URLSession = .shared,
        interceptors: [any RequestInterceptor] = [],
        maxRetries: Int = 3,
        clock: any BackoffClock = TaskBackoffClock(),
        logger: (any LoggerProtocol)? = nil,
        timeProvider: any TimeProvider
    ) {
        self.timeProvider = timeProvider
        self.session = session
        self.ownsSession = false
        self.interceptors = interceptors
        self.maxRetries = max(0, maxRetries)
        self.clock = clock
        self.logger = logger
    }

    /// Initialises the client by creating a new URLSession internally.
    ///
    /// The client owns the created session and will invalidate it on `dispose()`.
    public init(
        configuration: URLSessionConfiguration,
        interceptors: [any RequestInterceptor] = [],
        maxRetries: Int = 3,
        clock: any BackoffClock = TaskBackoffClock(),
        logger: (any LoggerProtocol)? = nil
    ) {
        self.init(
            configuration: configuration, interceptors: interceptors, maxRetries: maxRetries,
            clock: clock, logger: logger, timeProvider: SystemTimeProvider()
        )
    }

    /// As `init(configuration:...)`, timing the durations in the logs with `timeProvider`.
    public init(
        configuration: URLSessionConfiguration,
        interceptors: [any RequestInterceptor] = [],
        maxRetries: Int = 3,
        clock: any BackoffClock = TaskBackoffClock(),
        logger: (any LoggerProtocol)? = nil,
        timeProvider: any TimeProvider
    ) {
        self.timeProvider = timeProvider
        self.session = URLSession(configuration: configuration)
        self.ownsSession = true
        self.interceptors = interceptors
        self.maxRetries = max(0, maxRetries)
        self.clock = clock
        self.logger = logger
    }

    /// Cancels this client's in-flight requests; later calls throw with code `.cancelled`.
    /// The URLSession is only invalidated when the client created it.
    public nonisolated func dispose() {
        inFlight.dispose()
        if ownsSession {
            session.invalidateAndCancel()
        }
    }

    /// Executes the given network request, applying interceptors and retry logic.
    public func execute(_ request: NetworkRequest) async throws -> NetworkResponse {
        try await execute(request, followRedirects: true)
    }

    /// `followRedirects: false` is for requests whose body must not be sent anywhere else.
    func execute(_ request: NetworkRequest, followRedirects: Bool) async throws -> NetworkResponse {
        guard !inFlight.isDisposed else { throw NetworkServiceError.disposed }
        var adapted = request
        for interceptor in interceptors {
            adapted = try await interceptor.adapt(adapted)
        }
        logRequest(adapted)

        var attempt = 0
        while true {
            try Task.checkCancellation()
            let retriesLeft = attempt < maxRetries && Self.isRepeatable(adapted)
            var retryAfter: Double?
            do {
                let response = try await perform(adapted, followRedirects: followRedirects)
                for interceptor in interceptors {
                    interceptor.didReceive(response, for: adapted)
                }
                if response.isSuccess { return response }
                guard retriesLeft, Self.retryableStatuses.contains(response.statusCode) else {
                    throw fail(.status(response), for: adapted)
                }
                retryAfter = Self.retryAfter(in: response.headers)
            } catch let error as NetworkServiceError {
                throw error
            } catch {
                if error is CancellationError || Task.isCancelled { throw CancellationError() }
                if inFlight.isDisposed { throw NetworkServiceError.disposed }
                guard retriesLeft, Self.isTransient(error) else {
                    throw fail(Self.map(error), for: adapted)
                }
            }
            try await clock.sleep(nanoseconds: Backoff.nanoseconds(attempt: attempt, retryAfter: retryAfter))
            if inFlight.isDisposed { throw NetworkServiceError.disposed }
            attempt += 1
        }
    }

    // MARK: - Private

    private static let retryableStatuses: Set<Int> = [408, 429, 500, 502, 503, 504]

    private static let transientCodes: Set<URLError.Code> = [
        .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost, .dnsLookupFailed,
        .notConnectedToInternet, .secureConnectionFailed, .badServerResponse, .cannotParseResponse,
        .zeroByteResource, .resourceUnavailable, .internationalRoamingOff, .callIsActive, .dataNotAllowed
    ]

    private static func isRepeatable(_ request: NetworkRequest) -> Bool {
        switch request.method {
        case .get, .head, .put, .delete: return true
        case .post, .patch:
            return request.headers.keys.contains { $0.caseInsensitiveCompare("Idempotency-Key") == .orderedSame }
        }
    }

    private static func isTransient(_ error: any Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        return transientCodes.contains(urlError.code)
    }

    private static func retryAfter(in headers: [String: String]) -> Double? {
        guard let raw = headers.first(where: { $0.key.caseInsensitiveCompare("Retry-After") == .orderedSame }),
              let seconds = Double(raw.value.trimmingCharacters(in: .whitespaces)),
              seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }

    private func perform(_ request: NetworkRequest, followRedirects: Bool) async throws -> NetworkResponse {
        guard let url = URL(string: request.url) else {
            throw NetworkServiceError(code: .unknown, message: "Invalid URL")
        }
        var urlRequest = URLRequest(url: url, timeoutInterval: request.timeoutSeconds)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }

        let exchange = HTTPExchange()
        let id = inFlight.add(exchange)
        defer { inFlight.remove(id) }

        let start = timeProvider.now()
        let (data, response) = try await exchange.run(
            urlRequest, on: session, timeout: request.timeoutSeconds, followRedirects: followRedirects
        )
        guard let http = response as? HTTPURLResponse else {
            throw NetworkServiceError(code: .unknown, message: "Non-HTTP response")
        }
        let headers = http.allHeaderFields.reduce(into: [String: String]()) { result, pair in
            result["\(pair.key)"] = "\(pair.value)"
        }
        logger?.debug(
            "← \(http.statusCode) \(Redaction.redactURL(request.url))",
            metadata: [
                "durationMs": "\(timeProvider.now().millisecondsSinceEpoch - start.millisecondsSinceEpoch)",
                "bodySize": "\(data.count)"
            ]
        )
        return NetworkResponse(statusCode: http.statusCode, data: data, headers: headers)
    }

    private func logRequest(_ request: NetworkRequest) {
        guard let logger else { return }
        let headers = Redaction.redactMap(request.headers)
        logger.debug(
            "→ \(request.method.rawValue) \(Redaction.redactURL(request.url))",
            metadata: [
                "headers": headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", "),
                "bodySize": "\(request.body?.count ?? 0)"
            ]
        )
    }

    private func fail(_ error: NetworkServiceError, for request: NetworkRequest) -> NetworkServiceError {
        // The underlying error can carry the full URL, so it is not handed to the logger.
        logger?.error(
            "✗ \(request.method.rawValue) \(Redaction.redactURL(request.url))",
            metadata: ["code": error.code.rawValue]
        )
        return error
    }

    private static func map(_ error: any Error) -> NetworkServiceError {
        let code: SyzygyErrorCode
        let message: String
        switch (error as? URLError)?.code {
        case .timedOut?: (code, message) = (.timeout, "Request timed out")
        case .cancelled?: (code, message) = (.cancelled, "Request cancelled")
        case .some: (code, message) = (.networkUnavailable, error.localizedDescription)
        case nil: (code, message) = (.unknown, error.localizedDescription)
        }
        return NetworkServiceError(code: code, message: message, underlyingError: error)
    }
}

// MARK: - ExchangeRegistry

/// Tracks in-flight exchanges so `dispose()` can cancel them without touching the session.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
private final class ExchangeRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var exchanges: [UUID: HTTPExchange] = [:]
    private var disposed = false

    var isDisposed: Bool { lock.withLock { disposed } }

    func add(_ exchange: HTTPExchange) -> UUID {
        let id = UUID()
        let cancelNow = lock.withLock { () -> Bool in
            exchanges[id] = exchange
            return disposed
        }
        if cancelNow { exchange.cancel() }
        return id
    }

    func remove(_ id: UUID) {
        lock.withLock { exchanges[id] = nil }
    }

    func dispose() {
        let current = lock.withLock { () -> [HTTPExchange] in
            disposed = true
            return Array(exchanges.values)
        }
        current.forEach { $0.cancel() }
    }
}
