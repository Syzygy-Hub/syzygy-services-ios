import Foundation
import SyzygyFoundation

// MARK: - Interceptor Protocol

/// A request/response interceptor that can modify or observe network traffic.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public protocol RequestInterceptor: Sendable {
    /// Called before a request is sent. Returns the (possibly modified) request.
    func adapt(_ request: NetworkRequest) async throws -> NetworkRequest
    /// Called after a response is received, including non-2xx responses.
    func didReceive(_ response: NetworkResponse, for request: NetworkRequest)
}

@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public extension RequestInterceptor {
    func adapt(_ request: NetworkRequest) async throws -> NetworkRequest { request }
    func didReceive(_ response: NetworkResponse, for request: NetworkRequest) {}
}

// MARK: - NetworkServiceError

/// A network-layer error conforming to `SyzygyError`.
///
/// For a non-2xx response `statusCode`, `headers` and `body` are set and `message` is
/// `"HTTP <status>"`. The message never contains the body or the query string.
public struct NetworkServiceError: SyzygyError, CustomStringConvertible, CustomDebugStringConvertible {
    public let code: SyzygyErrorCode
    public let message: String
    public let severity: SyzygyErrorSeverity
    public let underlyingError: (any Error)?
    /// The HTTP status, when a response was received.
    public let statusCode: Int?
    /// The response headers (empty when no response was received).
    public let headers: [String: String]
    /// The response body, when a response was received.
    public let body: Data?

    /// Creates a `NetworkServiceError`.
    public init(
        code: SyzygyErrorCode,
        message: String,
        severity: SyzygyErrorSeverity = .error,
        underlyingError: (any Error)? = nil,
        statusCode: Int? = nil,
        headers: [String: String] = [:],
        body: Data? = nil
    ) {
        self.code = code
        self.message = message
        self.severity = severity
        self.underlyingError = underlyingError
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    /// Leaves out headers, body and the underlying error, so printing the error is safe.
    public var description: String { "NetworkServiceError(\(code.rawValue): \(message))" }
    public var debugDescription: String { description }

    static func status(_ response: NetworkResponse) -> NetworkServiceError {
        let status = response.statusCode
        let code: SyzygyErrorCode
        switch status {
        case 401: code = .unauthenticated
        case 403: code = .forbidden
        case 404: code = .notFound
        case 400...499: code = SyzygyErrorCode(rawValue: "client_error_\(status)")
        case 500...599: code = SyzygyErrorCode(rawValue: "server_error_\(status)")
        case 300...399: code = SyzygyErrorCode(rawValue: "redirect_\(status)")
        default: code = SyzygyErrorCode(rawValue: "http_\(status)")
        }
        return NetworkServiceError(
            code: code, message: "HTTP \(status)",
            statusCode: status, headers: response.headers, body: response.data
        )
    }

    static var disposed: NetworkServiceError {
        NetworkServiceError(code: .cancelled, message: "NetworkClient has been disposed")
    }
}

// MARK: - BackoffClock

/// A clock abstraction used for retry and reconnect back-off delays.
///
/// Inject `MockBackoffClock` (in `SyzygyServicesTesting`) to make retry timing instantaneous.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public protocol BackoffClock: Sendable {
    /// Suspends the caller for the given number of nanoseconds.
    func sleep(nanoseconds: UInt64) async throws
}

/// The default `BackoffClock` that delegates to `Task.sleep`.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public struct TaskBackoffClock: BackoffClock {
    public init() {}
    public func sleep(nanoseconds: UInt64) async throws {
        try await Task.sleep(nanoseconds: nanoseconds)
    }
}

/// The back-off policy shared by all platforms: `random(0, min(8000 ms, 500 ms * 2^n))`.
enum Backoff {
    static let baseMs: Double = 500
    static let capMs: Double = 8_000

    static func nanoseconds(attempt: Int, retryAfter: Double? = nil) -> UInt64 {
        let delayMs: Double
        if let retryAfter {
            delayMs = min(capMs, retryAfter * 1000)
        } else {
            delayMs = Double.random(in: 0...min(capMs, baseMs * pow(2, Double(attempt))))
        }
        return UInt64(delayMs * 1_000_000)
    }
}
