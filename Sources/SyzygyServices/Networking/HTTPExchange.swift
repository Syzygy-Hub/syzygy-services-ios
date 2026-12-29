import Foundation
import SyzygyFoundation

/// One HTTP exchange over a `URLSessionDataTask`, with a deadline that covers the whole
/// exchange (including the body) and cooperative cancellation.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
final class HTTPExchange: @unchecked Sendable {

    static let defaultTimeout: Double = 30

    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var timedOut = false
    private var cancelled = false

    /// Cancels the underlying task. Safe to call at any time.
    func cancel() {
        lock.withLock {
            cancelled = true
            task?.cancel()
        }
    }

    func run(
        _ request: URLRequest,
        on session: URLSession,
        timeout: Double,
        followRedirects: Bool = true
    ) async throws -> (Data, URLResponse) {
        let limit = timeout.isFinite && timeout > 0 ? timeout : Self.defaultTimeout
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Only `cancel()` is called on it from another thread, which DispatchWorkItem allows.
                nonisolated(unsafe) let deadline = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.lock.withLock {
                        self.timedOut = true
                        self.task?.cancel()
                    }
                }
                let task = session.dataTask(with: request) { [self] data, response, error in
                    deadline.cancel()
                    let expired = lock.withLock { timedOut }
                    if expired {
                        continuation.resume(throwing: URLError(.timedOut))
                    } else if let error {
                        continuation.resume(throwing: error)
                    } else if let response {
                        continuation.resume(returning: (data ?? Data(), response))
                    } else {
                        continuation.resume(throwing: URLError(.badServerResponse))
                    }
                }
                if #available(iOS 15.0, macOS 12.0, tvOS 15.0, watchOS 8.0, *) {
                    task.delegate = RedirectGuard(forwardingTo: session.delegate, follow: followRedirects)
                } else if !followRedirects {
                    // Redirects cannot be refused here, so do not send at all.
                    // Never resumed, so its completion handler does not run.
                    continuation.resume(throwing: URLError(.unsupportedURL))
                    return
                }
                lock.withLock {
                    self.task = task
                    // Resume even when already cancelled, so the completion handler always runs.
                    task.resume()
                    if cancelled { task.cancel() }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: deadline)
            }
        } onCancel: {
            self.cancel()
        }
    }
}

/// Keeps `Authorization` on same-origin redirects and removes sensitive headers from the others,
/// after letting the app's own session delegate (if it handles redirects) have its say.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
final class RedirectGuard: NSObject, URLSessionTaskDelegate {

    private let next: (any URLSessionTaskDelegate)?
    private let follow: Bool

    init(forwardingTo delegate: (any URLSessionDelegate)?, follow: Bool) {
        self.next = delegate as? any URLSessionTaskDelegate
        self.follow = follow
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // Refused redirects end the task with the 3xx response; the app's delegate is not asked.
        guard follow else { return completionHandler(nil) }
        let original = task.originalRequest?.url
        let authorization = task.originalRequest?.value(forHTTPHeaderField: "Authorization")
        let sanitize: @Sendable (URLRequest?) -> URLRequest? = { proposed in
            guard var proposed else { return nil }
            if Self.sameOrigin(original, proposed.url) {
                // URLSession drops it on every redirect; keep it while the origin is unchanged.
                proposed.setValue(authorization, forHTTPHeaderField: "Authorization")
            } else {
                Self.removeSensitiveHeaders(from: &proposed)
            }
            return proposed
        }
        let selector = #selector(
            URLSessionTaskDelegate.urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:)
        )
        if let next, next.responds(to: selector) {
            next.urlSession?(
                session, task: task, willPerformHTTPRedirection: response, newRequest: request
            ) { completionHandler(sanitize($0)) }
        } else {
            completionHandler(sanitize(request))
        }
    }

    /// Drops every header that redaction treats as sensitive.
    static func removeSensitiveHeaders(from request: inout URLRequest) {
        let names = (request.allHTTPHeaderFields ?? [:]).keys.filter(Redaction.isSensitive)
        for name in names + ["Authorization", "Proxy-Authorization"] {
            request.setValue(nil, forHTTPHeaderField: name)
        }
    }

    static func sameOrigin(_ lhs: URL?, _ rhs: URL?) -> Bool {
        guard let lhs, let rhs else { return false }
        func port(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.host?.lowercased() == rhs.host?.lowercased()
            && port(lhs) == port(rhs)
    }
}
