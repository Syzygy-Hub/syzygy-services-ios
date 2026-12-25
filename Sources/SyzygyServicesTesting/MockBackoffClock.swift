import Foundation
import SyzygyServices

/// A `BackoffClock` that records delays and returns at once.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public final class MockBackoffClock: BackoffClock, @unchecked Sendable {
    private let lock = NSLock()
    private var delays: [UInt64] = []

    public init() {}

    /// The delays requested so far, in nanoseconds.
    public var recordedDelays: [UInt64] {
        lock.withLock { delays }
    }

    public func sleep(nanoseconds: UInt64) async throws {
        lock.withLock { delays.append(nanoseconds) }
        try Task.checkCancellation()
    }
}
