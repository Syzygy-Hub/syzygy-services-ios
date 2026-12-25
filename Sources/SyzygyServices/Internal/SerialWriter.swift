import Foundation
import SyzygyFoundation

/// Runs asynchronous storage writes one at a time, in the order they were enqueued.
/// A failed write is logged; the caller's in-memory state is not rolled back.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
final class SerialWriter: @unchecked Sendable {

    private let lock = NSLock()
    private var last: Task<Void, Never>?
    private let logger: (any LoggerProtocol)?

    init(logger: (any LoggerProtocol)?) {
        self.logger = logger
    }

    func enqueue(_ label: String, _ operation: @escaping @Sendable () async throws -> Void) {
        lock.withLock {
            let previous = last
            let logger = logger
            last = Task {
                await previous?.value
                do {
                    try await operation()
                } catch {
                    let code = (error as? any SyzygyError)?.code.rawValue ?? "unknown"
                    logger?.error("Storage write failed: \(label)", metadata: ["code": code])
                }
            }
        }
    }

    /// Waits for every write enqueued before this call.
    func wait() async {
        await lock.withLock { last }?.value
    }
}
