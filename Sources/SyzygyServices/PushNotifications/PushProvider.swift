import Foundation
import SyzygyFoundation
#if canImport(UserNotifications)
import UserNotifications
#endif

// MARK: - PushSubscription

/// Returned by the listener methods. Call `cancel()` to stop receiving.
/// Discarding the handle keeps the listener.
public final class PushSubscription: @unchecked Sendable {
    private let lock = NSLock()
    private var onCancel: (@Sendable () -> Void)?

    public init(_ onCancel: @escaping @Sendable () -> Void) {
        self.onCancel = onCancel
    }

    public func cancel() {
        let action = lock.withLock { () -> (@Sendable () -> Void)? in
            defer { onCancel = nil }
            return onCancel
        }
        action?()
    }
}

// MARK: - PushProvider

/// Push registration and handling, independent of the delivery service. The app forwards the
/// device token and incoming notifications from APNs, FCM or another service.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public protocol PushProvider: Sendable {
    /// Requests the user's permission to show notifications.
    func requestPermission() async -> Bool
    /// Stores the device or registration token and tells token listeners if it changed.
    func registerToken(_ token: String)
    /// The current token, or `nil`.
    var deviceToken: String? { get }
    /// Forgets the token and calls token listeners with `nil`.
    func unregister()
    /// Listens for token changes; `nil` means unregistered.
    @discardableResult
    func onToken(_ listener: @escaping @Sendable (String?) -> Void) -> PushSubscription
    /// Listens for received notifications.
    @discardableResult
    func onNotification(_ listener: @escaping @Sendable (NotificationPayload) -> Void) -> PushSubscription
    /// Listens for taps. The latest tap made before any tap listener existed is delivered to the first one.
    @discardableResult
    func onNotificationTap(_ listener: @escaping @Sendable (NotificationPayload) -> Void) -> PushSubscription
    /// Parses a received notification and delivers it to the received listeners.
    @discardableResult
    func handleNotification(_ raw: [AnyHashable: Any]) -> NotificationPayload
    /// Parses a tapped notification and delivers it to the tap listeners.
    @discardableResult
    func handleNotificationTap(_ raw: [AnyHashable: Any]) -> NotificationPayload
}

@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public extension PushProvider {
    /// Registers the APNs token from `didRegisterForRemoteNotificationsWithDeviceToken` as hex.
    func registerToken(_ token: Data) {
        registerToken(token.map { String(format: "%02x", $0) }.joined())
    }
}

// MARK: - SyzygyPushProvider

/// The default `PushProvider`. Permission comes from `UNUserNotificationCenter` unless the app
/// supplies its own request.
@available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
public final class SyzygyPushProvider: PushProvider, @unchecked Sendable {

    /// The storage identifier of the persisted device token.
    public static let tokenStorageIdentifier = "com.syzygy.push.deviceToken"
    private static var tokenKey: StorageKey<String> { StorageKey(identifier: tokenStorageIdentifier) }

    private typealias Listeners<Value> = [(id: UUID, call: @Sendable (Value) -> Void)]

    private let storage: (any SyzygyFoundation.StorageProvider)?
    private let permission: @Sendable () async -> Bool
    private let writer: SerialWriter
    private let lock = NSLock()
    private var token: String?
    private var tokenChanged = false
    private var restoreTask: Task<Void, Never>?
    private var tokenListeners: Listeners<String?> = []
    private var receivedListeners: Listeners<NotificationPayload> = []
    private var tapListeners: Listeners<NotificationPayload> = []
    private var pendingTap: NotificationPayload?

    /// Initialises the provider and starts restoring the stored token.
    /// - Parameters:
    ///   - storage: Persists the token across launches when set.
    ///   - permission: Replaces the `UNUserNotificationCenter` permission request.
    ///   - logger: Optional logger for storage failures.
    public init(
        storage: (any SyzygyFoundation.StorageProvider)? = nil,
        permission: (@Sendable () async -> Bool)? = nil,
        logger: (any LoggerProtocol)? = nil
    ) {
        self.storage = storage
        self.permission = permission ?? { await Self.systemPermission() }
        self.writer = SerialWriter(logger: logger)
        if let storage {
            restoreTask = Task { [weak self] in
                let stored = try? await storage.get(Self.tokenKey)
                self?.apply(restored: stored)
            }
        }
    }

    /// Waits for the stored token to be loaded.
    public func restore() async {
        await restoreTask?.value
    }

    /// Waits until the storage writes requested so far have finished.
    public func waitForPendingWrites() async {
        await writer.wait()
    }

    public func requestPermission() async -> Bool {
        await permission()
    }

    public var deviceToken: String? {
        lock.withLock { token }
    }

    public func registerToken(_ token: String) {
        let listeners = lock.withLock { () -> Listeners<String?> in
            guard self.token != token else { return [] }
            self.token = token
            tokenChanged = true
            if let storage {
                writer.enqueue("save push token") { try await storage.set(token, for: Self.tokenKey) }
            }
            return tokenListeners
        }
        listeners.forEach { $0.call(token) }
    }

    public func unregister() {
        let listeners = lock.withLock { () -> Listeners<String?> in
            token = nil
            tokenChanged = true
            if let storage {
                writer.enqueue("delete push token") { try await storage.remove(Self.tokenKey) }
            }
            return tokenListeners
        }
        listeners.forEach { $0.call(nil) }
    }

    @discardableResult
    public func onToken(_ listener: @escaping @Sendable (String?) -> Void) -> PushSubscription {
        let id = UUID()
        lock.withLock { tokenListeners.append((id, listener)) }
        return PushSubscription { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.tokenListeners.removeAll { $0.id == id } }
        }
    }

    @discardableResult
    public func onNotification(
        _ listener: @escaping @Sendable (NotificationPayload) -> Void
    ) -> PushSubscription {
        let id = UUID()
        lock.withLock { receivedListeners.append((id, listener)) }
        return PushSubscription { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.receivedListeners.removeAll { $0.id == id } }
        }
    }

    @discardableResult
    public func onNotificationTap(
        _ listener: @escaping @Sendable (NotificationPayload) -> Void
    ) -> PushSubscription {
        let id = UUID()
        let kept = lock.withLock { () -> NotificationPayload? in
            tapListeners.append((id, listener))
            defer { pendingTap = nil }
            return pendingTap
        }
        if let kept { listener(kept) }
        return PushSubscription { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.tapListeners.removeAll { $0.id == id } }
        }
    }

    @discardableResult
    public func handleNotification(_ raw: [AnyHashable: Any]) -> NotificationPayload {
        let payload = NotificationPayload.parse(raw)
        lock.withLock { receivedListeners }.forEach { $0.call(payload) }
        return payload
    }

    @discardableResult
    public func handleNotificationTap(_ raw: [AnyHashable: Any]) -> NotificationPayload {
        let payload = NotificationPayload.parse(raw)
        let listeners = lock.withLock { () -> Listeners<NotificationPayload> in
            if tapListeners.isEmpty { pendingTap = payload }
            return tapListeners
        }
        listeners.forEach { $0.call(payload) }
        return payload
    }

    // MARK: - Private

    private func apply(restored: String?) {
        lock.withLock {
            if !tokenChanged { token = restored }
        }
    }

    private static func systemPermission() async -> Bool {
#if canImport(UserNotifications) && !os(tvOS)
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
                continuation.resume(returning: granted)
            }
        }
#else
        return false
#endif
    }
}
