[![iOS](https://img.shields.io/badge/iOS-Swift-7F77DD?style=flat)](https://developer.apple.com/ios/) [![Swift](https://img.shields.io/badge/Swift-6.0-1D9E75?logo=swift&logoColor=white&style=flat)](https://swift.org) [![CI](https://img.shields.io/github/actions/workflow/status/Syzygy-Hub/syzygy-services-ios/ci.yml?label=ci&style=flat)](https://github.com/Syzygy-Hub/syzygy-services-ios/actions/workflows/ci.yml) [![Version](https://img.shields.io/badge/version-3.5.7-D85A30?style=flat)](https://github.com/Syzygy-Hub/syzygy-services-ios/releases) [![License](https://img.shields.io/badge/License-MIT-green?style=flat)](LICENSE)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/Syzygy-Hub/.github/main/brand/assets/banners/syzygy-banner-dark-1200.png">
  <img src="https://raw.githubusercontent.com/Syzygy-Hub/.github/main/brand/assets/banners/syzygy-banner-light-1200.png" alt="Syzygy" width="600">
</picture>

# syzygy-services-ios

Concrete I/O service implementations for the Syzygy iOS ecosystem — networking, persistence, auth, file management, push notifications, device services, remote config, analytics, crash reporting, and WebSocket.

---

## Modules

| Module | Description |
|---|---|
| **Networking** | URLSession-backed HTTP client with retry, and an authenticated client with an allowed-host list |
| **Connectivity** | Online/offline detector (`NWPathMonitor`) for Foundation's `ConnectivityProvider` |
| **Persistence** | Keychain (secure) and UserDefaults (non-secure) storage providers |
| **Auth** | Token storage in the Keychain, single-flight token refresh, biometrics |
| **FileManagement** | FileProvider protocol + FileManager-backed file I/O |
| **PushNotifications** | Vendor-independent token, payload and tap routing (APNs, FCM or others) |
| **DeviceServices** | Device ID, OS version and app version |
| **RemoteConfig** | Networked remote config with typed reads and cache TTL |
| **Analytics / CrashReporting** | `CrashReporter` protocol; console implementations are in `SyzygyServicesTesting` |
| **WebSocket** | Foundation's `WebSocketProvider` with reconnect, handshake headers and heartbeat |

---

## Installation

Add the dependency in your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/Syzygy-Hub/syzygy-services-ios", from: "3.5.7")
]
```

Then add `SyzygyServices` to your app target, and `SyzygyServicesTesting` to test or preview targets:

```swift
.target(
    name: "YourTarget",
    dependencies: [
        .product(name: "SyzygyServices", package: "syzygy-services-ios")
    ]
)
```

---

## Requirements

- iOS 17.0+ / macOS 14.0+
- Swift 6.0+
- Xcode 16.0+

---

## Dependencies

| Package | Version |
|---|---|
| syzygy-foundation-ios | 3.5.0 |

---

## Sign-in and token refresh

```swift
import SyzygyFoundation
import SyzygyServices

let auth = SyzygyAuthProvider(
    refreshConfig: TokenRefreshConfig(
        endpoint: "https://id.example.com/oauth/token",
        clientId: "my-app"
    )
)

func start() async {
    await auth.restore() // the stored token loads asynchronously
}

func signedIn(accessToken: String, refreshToken: String) {
    auth.authenticate(token: AuthToken(accessToken: accessToken, refreshToken: refreshToken))
}
```

`refresh()` sends `grant_type=refresh_token` (form-encoded, or JSON with `encoding: .json`). A 400 or
401 signs the user out; any other failure keeps the token. Concurrent calls share one request.
The request never follows a redirect; if you pass your own `NetworkClientProtocol`, it must not either.
`refresh()` returns after the new token has been written to storage, or the rejected one removed.

## HTTP

```swift
let network = URLSessionNetworkClient() // up to 3 retries for GET, HEAD, PUT, DELETE

let api = AuthenticatedNetworkClient(
    base: network,
    auth: auth,
    allowedHosts: ["api.example.com", "*.cdn.example.com"]
)

func loadProfile() async throws -> Data {
    do {
        let request = NetworkRequest(url: "https://api.example.com/me", method: .get)
        return try await api.execute(request).data
    } catch let error as NetworkServiceError {
        print(error.code.rawValue, error.statusCode ?? 0)
        throw error
    }
}
```

Every final non-2xx response throws. `POST` and `PATCH` are retried only with an `Idempotency-Key`
header. The bearer token is only sent over `https` to allowed hosts. `*.example.com` covers
subdomains, not `example.com` itself. If you wrap your own `NetworkClientProtocol`, it must not
forward `Authorization` to another origin on redirect (`URLSessionNetworkClient` does not).

## Certificate pinning

Give the client your own `URLSession` whose delegate checks the server certificate. The client never
invalidates a session you pass in.

```swift
import CryptoKit
import Foundation

final class PinningDelegate: NSObject, URLSessionDelegate {
    /// Base64 SHA-256 of the DER certificates you accept (include a backup).
    let pins: Set<String>

    init(pins: Set<String>) { self.pins = pins }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            return completionHandler(.performDefaultHandling, nil)
        }
        let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []
        let pinned = chain.contains { certificate in
            let hash = SHA256.hash(data: SecCertificateCopyData(certificate) as Data)
            return pins.contains(Data(hash).base64EncodedString())
        }
        if pinned && SecTrustEvaluateWithError(trust, nil) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

let pinnedSession = URLSession(
    configuration: .default,
    delegate: PinningDelegate(pins: ["replace-with-your-pin"]),
    delegateQueue: nil
)
let pinnedNetwork = URLSessionNetworkClient(session: pinnedSession)
```

Pass the same session to `URLSessionWebSocketProvider(session:)`, and pass `pinnedNetwork` as
`SyzygyAuthProvider(networkClient:)` so token refresh is pinned too.

## Storage

```swift
let secure = KeychainStorageProvider() // AfterFirstUnlockThisDeviceOnly by default
let settings = UserDefaultsStorageProvider()

func saveSettings() async throws {
    try await secure.set("value", for: StorageKey<String>(identifier: "api.secret"))
    try await settings.set(true, for: StorageKey<Bool>(identifier: "onboarded"))
    try await settings.clear() // removes only keys written by this provider
}
```

## Biometrics

```swift
func unlock() async -> Bool {
    guard auth.canUseBiometric() else { return false }
    return await auth.authenticateWithBiometric(reason: "Unlock your account")
}
```

Add `NSFaceIDUsageDescription` to the app's Info.plist. Without it, Face ID reports unavailable.
Inject your own `BiometricAuthenticator` to replace the `LAContext` default.

### Limits

- It is a yes/no check inside the app.
- It does not encrypt or bind the stored token.
- A jailbroken or modified app can bypass it.
- The server must verify anything sensitive.
- Which biometrics count is decided by the platform (Face ID or Touch ID here) or by your own adapter.

## Online or offline

```swift
import Combine

let connectivity = NWPathConnectivityProvider()

func watchNetwork() -> AnyCancellable {
    connectivity.statePublisher.sink { state in
        print(state) // unknown, then connected or disconnected, delivered on a background queue
    }
}
```

Call `connectivity.dispose()` when you no longer need it.

## Redaction

Secrets are hidden in logged URLs, URLs inside text, headers, analytics properties, crash metadata and
breadcrumbs, by key name (ignoring case, `-` and `_`): passwords, tokens, API keys, signatures, card
and similar fields. In a URL, the userinfo and the whole fragment are hidden, and in query parameters `key`
and `sig` are hidden too.

## Clocks

`SyzygyAuthProvider`, `AuthenticatedNetworkClient`, `URLSessionNetworkClient`,
`NetworkedRemoteConfigProvider`, `InMemoryRemoteConfigProvider` and `ConsoleCrashReporter` have an
initialiser taking a Foundation `TimeProvider`, for tests and demos; without one they use the system clock.

## WebSocket

```swift
let socket = URLSessionWebSocketProvider(headerProvider: {
    ["Authorization": "Bearer \(auth.state.token?.accessToken ?? "")"]
})

func chat() async throws {
    let messages = await socket.messages()
    try await socket.connect(to: URL(string: "wss://chat.example.com/socket")!)
    try await socket.send(text: "hello")
    for await message in messages {
        print(message)
    }
}
```

Handshake headers are your responsibility: the allowed-host rule of `AuthenticatedNetworkClient` does
not apply to sockets, so only send a token to URLs you trust. An unexpected drop reconnects up to
three times; `disconnect()` stops that. Streams end on `dispose()`. Pings are sent every 30 seconds
(`heartbeatInterval: 0` turns them off).

## Push notifications

```swift
let push = SyzygyPushProvider(storage: KeychainStorageProvider())

func setUpPush() async {
    push.onToken { token in print(token == nil ? "remove the token" : "send the token to your server") }
    push.onNotification { payload in print(payload.title ?? "", payload.data) }
    push.onNotificationTap { payload in print("open", payload.route ?? "/") }
    _ = await push.requestPermission()
}
```

A tap that arrives before the first tap listener is kept and delivered to it. Keep the returned
`PushSubscription` to `cancel()` a listener.

### APNs hookup

1. Xcode → target → Signing & Capabilities → *Push Notifications* (and *Background Modes → Remote
   notifications* for `content-available` pushes).
2. After permission is granted, call `UIApplication.shared.registerForRemoteNotifications()`.
3. Forward the callbacks:

```swift
#if canImport(UIKit)
import UIKit
import UserNotifications

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        push.registerToken(token)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        push.handleNotification(notification.request.content.userInfo)
        return [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        push.handleNotificationTap(response.notification.request.content.userInfo)
    }
}
#endif
```

### FCM hookup

Services has no Firebase dependency. Add the Firebase Messaging SDK to your **app** only, then:

1. Set up APNs as above and hand the APNs token to Firebase (`Messaging.messaging().apnsToken`).
2. In `MessagingDelegate.messaging(_:didReceiveRegistrationToken:)`, call
   `push.registerToken(fcmToken)` with the string. Do this instead of registering the APNs `Data`.
3. Forward `userInfo` to `handleNotification` / `handleNotificationTap` exactly as above. APNs, FCM
   `{notification, data}` and flat maps are all parsed.

## Testing

`SyzygyServicesTesting` has `ConsoleAnalyticsProvider`, `ConsoleCrashReporter`,
`InMemoryRemoteConfigProvider` and `MockBackoffClock`.

```swift
import SyzygyServicesTesting

let analytics = ConsoleAnalyticsProvider() // prints in debug builds only, redacted
let crashes = ConsoleCrashReporter()
let config = InMemoryRemoteConfigProvider(initialValues: ["limit": 10])
let fastRetries = URLSessionNetworkClient(clock: MockBackoffClock())
```

---

## Ecosystem

This repo is part of the **Syzygy** cross-platform mobile ecosystem. See the [ecosystem architecture](https://github.com/Syzygy-Hub/.github/blob/main/engineering/architecture/syzygy-ecosystem.md) for how the layers fit together.

---

## License

MIT. Copyright (c) 2026 [Ayush Kumar Sethi](https://github.com/aks5686). See [LICENSE](LICENSE).
