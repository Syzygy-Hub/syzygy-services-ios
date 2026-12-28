import Combine
import Foundation
import Network
import SyzygyFoundation

/// A `SyzygyFoundation.ConnectivityProvider` backed by `NWPathMonitor`.
///
/// - The state is `.unknown` until the first path arrives. A satisfied path is `.connected`,
///   anything else `.disconnected`.
/// - `statePublisher` gives a new subscriber the current state, then only changes. It is delivered
///   on a background queue.
/// - After `dispose()` the publisher is finished and `state` no longer changes.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public final class NWPathConnectivityProvider: ConnectivityProvider, @unchecked Sendable {

    /// Starts watching with a handler for path statuses, and returns how to stop.
    typealias Monitor = (@escaping @Sendable (NWPath.Status) -> Void) -> @Sendable () -> Void

    private let subject = CurrentValueSubject<ConnectivityState, Never>(.unknown)
    // Recursive, so a subscriber may call back into the provider.
    private let lock = NSRecursiveLock()
    private var disposed = false
    private var stop: (@Sendable () -> Void)?

    /// Starts monitoring the device's network path.
    public convenience init() {
        self.init(monitor: { handler in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { handler($0.status) }
            monitor.start(queue: DispatchQueue(label: "com.syzygy.connectivity"))
            return { monitor.cancel() }
        })
    }

    init(monitor: Monitor) {
        stop = monitor { [weak self] status in self?.update(status) }
    }

    deinit {
        stop?()
    }

    public var statePublisher: AnyPublisher<ConnectivityState, Never> {
        subject.eraseToAnyPublisher()
    }

    public var state: ConnectivityState {
        lock.withLock { subject.value }
    }

    public var isConnected: Bool { state.isConnected }

    /// Stops monitoring and finishes the publisher. Safe to call more than once.
    public func dispose() {
        let action = lock.withLock { () -> (@Sendable () -> Void)? in
            guard !disposed else { return nil }
            disposed = true
            subject.send(completion: .finished)
            defer { stop = nil }
            return stop
        }
        action?()
    }

    private func update(_ status: NWPath.Status) {
        let new: ConnectivityState = status == .satisfied ? .connected : .disconnected
        lock.withLock {
            guard !disposed, new != subject.value else { return }
            subject.send(new)
        }
    }
}
