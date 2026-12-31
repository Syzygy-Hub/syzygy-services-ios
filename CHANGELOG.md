# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [3.5.7] - 2026-12-31

### Added
- `NWPathConnectivityProvider`, an online/offline detector
- Initialisers taking a Foundation `TimeProvider` for token expiry, remote config age, log durations and breadcrumbs
- More redacted keys, and `key` and `sig` in URL query parameters
- What a biometric check does not protect, in the README and doc comments

### Changed
- Requires Foundation 3.5.7.

### Fixed
- Redacting long text no longer takes quadratic time
- URLs in analytics event names are redacted
- A URL fragment is now hidden whole, and query names are also read after `;`
- A URL inside text now ends only at white space, quotes, `<` or `>`, so `,`, `}` and `]` no longer cut a secret short
- A rejected `refresh()` now returns only after the old token has been removed; `signOut()` during the storage write wins
- A redirect to another origin drops every sensitive header, not only `Authorization` and `Proxy-Authorization`
- A logged value that starts with a URL is redacted as one URL first, so a space or quote no longer cuts a secret short
- `PlatformDeviceProvider` reads `model`, `systemName` and `identifierForVendor` on the main thread, as `UIDevice` requires
- An existing `<redacted>` is left as it is
- `ConsoleAnalyticsProvider.lastTrackedProperties()` and `ConsoleCrashReporter`'s metadata and breadcrumbs are returned redacted

## [3.5.0] - 2026-12-25

Requires syzygy-foundation-ios 3.5.0. Contains breaking changes.

### Added
- `TokenRefreshConfig` and single-flight refresh; `restore()` and `waitForPendingWrites()` on `SyzygyAuthProvider`
- `AuthenticatedNetworkClient` with an allowed-host list
- `BiometricAuthenticator` and `LocalBiometricAuthenticator` (`LAContext`)
- `KeychainAccessibility`; `statusCode`, `headers` and `body` on `NetworkServiceError`
- WebSocket handshake headers, heartbeat and `connectionStates()`
- `SyzygyPushProvider`, `PushSubscription`, APNs/FCM/flat payload parsing, tap routing
- Library product `SyzygyServicesTesting`

### Fixed
- The refresh request now sends the refresh token; signing out during a refresh is no longer undone; being offline no longer loses the session
- `disconnect()` no longer reconnects the WebSocket; `connect` now waits for the handshake
- Storage failures are thrown; `clear()` no longer removes other app data or the device ID
- `timeoutSeconds` limits the whole request, including the body; 5xx responses now throw
- Numbers and booleans in remote config are told apart
- The refresh request never follows a redirect; unfollowed 3xx errors are `redirect_<status>`
- Remote config drops keys removed on the server, and a JSON `null` falls back to the default
- One redaction list for headers, URLs, analytics, crash metadata and breadcrumbs
- `dispose()` no longer invalidates a session passed in by the app

### Migration
| 3.0.0 | 3.5.0 |
|---|---|
| Token restored in `init` | `await auth.restore()` before reading `state` at launch |
| `SyzygyAuthProvider(storage:networkClient:refreshEndpoint:)` | `SyzygyAuthProvider(storage:refreshConfig:networkClient:)`; `storage` is any `StorageProvider` |
| Refresh response decoded as `AuthToken` JSON | Endpoint must return `access_token`, `refresh_token`, `expires_in` |
| `get`/`set`/`remove`/`clear` synchronous | `async throws` (Foundation 3.5.0) |
| `getOrThrow(_:)` | `get(_:)`, which throws `SyzygyStorageError.decodingFailed` |
| `UserDefaultsStorageProvider.clear()` wiped the app domain | Removes only keys written by 3.5.0 or later; remove older keys yourself |
| Keychain items `WhenUnlocked` | `AfterFirstUnlockThisDeviceOnly`, applied when an item is next written; configurable |
| 5xx returned as a response | Throws `NetworkServiceError` (`server_error_<status>`) |
| `POST`/`PATCH` retried | Only with an `Idempotency-Key` header |
| Cancellation threw `NetworkServiceError(.cancelled)` | Throws `CancellationError` |
| `APNSPushProvider`, `deviceTokenString` | `SyzygyPushProvider`, `deviceToken` |
| `NotificationPayload(title:body:userInfo:)`, `make…` helpers | `NotificationPayload(title:body:data:)` or `parse(_:)`; `title`/`body` are optional |
| `onNotification` replaced the handler; `handleNotification(payload)` | Adds a listener; `handleNotification(userInfo)` |
| Services' `WebSocketProvider`, `WebSocketMessage`, `WebSocketError`, `WebSocketConnectionState` | Use the types in `SyzygyFoundation` |
| `URLSessionWebSocketProvider` streams finished on `disconnect()` | They finish on `dispose()` |
| `ConsoleAnalyticsProvider`, `ConsoleCrashReporter`, `InMemoryRemoteConfigProvider` | `import SyzygyServicesTesting` |
| Analytics properties `[String: String]` | `[String: AnalyticsValue]` |
| `JWTAuthProvider`, `AuthError` | Removed: use `SyzygyAuthProvider`, `AuthProviderError` |

## [3.0.0] - 2026-10-06

### Changed
- CI migrated from inline workflow to Syzygy-Hub reusable workflow (`ios-ci.yml`)
- Foundation dependency constraint updated to `>=3.0.0`

### Fixed
- Biometric TODO comments re-tagged to `TODO(Foundation-future)`
- `AuthProviderError.refreshNotImplemented` dead enum case removed
- WebSocket reconnect delay now uses injectable `BackoffClock`
- Updated for Foundation 3.0.0 protocol changes (`authenticateWithBiometric` return type, `refreshToken()`, `dispose()`)

---

## [1.2.0] - 2026-09-19

### Fixed
- `NetworkClient`: session invalidation only when client owns the session (`ownsSession` flag)
- `WebSocketProvider`: receive loop `Task` handle stored and cancelled on disconnect/dispose — no more leaked tasks
- `RedactionPolicy`: removed dead code in `redactMap()`

### Changed
- Biometric stubs moved from protocol extension to concrete type body — prepares for Foundation v1.2.0 biometric promotion
- PII redaction via `RedactionPolicy` — email, userId, traits, token and other sensitive keys redacted at the log sink
- Header redaction is now case-insensitive and covers `authorization`, `cookie`, `x-api-key`, `proxy-authorization`
- Canonical backoff policy: 500ms base, 2.0× multiplier, full jitter, 8 000ms cap, max 3 retries
- Foundation dependency updated to 1.2.0

## [1.1.0] - 2026-09-13

### Added

- Networking retry integration tests using URLProtocol mock (retry count, exponential backoff, server recovery, ceiling enforcement)
- Auth: real token-refresh HTTP flow wired to configurable endpoint; auto-refresh on expired JWT; refresh failure clears tokens and emits AuthState.unauthenticated
- RemoteConfig: cacheTtlSeconds parameter on NetworkedRemoteConfigProvider; fetch() returns cached values within TTL and hits network when stale
- WebSocket: binary payload send tests and mixed text+binary scenario tests
- WebSocket: `binaryMessages() -> AsyncStream<Data>` added to `WebSocketProvider` protocol and `URLSessionWebSocketProvider`; binary frames fan out to dedicated stream without UTF-8 conversion, matching Android's `binaryMessages: Flow<ByteArray>` interface
- PushNotifications: APNs integration documentation and NotificationPayload builder/factory helpers for common notification types (makeAlert, makeBackground, makeBadge); README PushNotifications section added
- Contract compliance test suite verifying every service implements the correct Foundation protocol and primary methods return expected types
- Networking: `BackoffClock` protocol and `TaskBackoffClock` default implementation injectable into `URLSessionNetworkClient`; deterministic retry backoff tests using `MockBackoffClock` (no real wall-clock sleep, matching Android coroutine-test-scheduler pattern)
- DeviceServices: `PlatformDeviceProvider` persists device UUID under `StorageKey` identifier `"syzygy.device.uuid"` in the system Keychain; UUID is generated exactly once and returned consistently on all subsequent calls and across provider re-instantiation
- Persistence: `StorageServiceError` type conforming to `SyzygyError`; `getOrThrow<T>(_:)` method on `UserDefaultsStorageProvider` and `KeychainStorageProvider` — throws `StorageServiceError` with descriptive message (key name, stored type, requested type) when stored data cannot be decoded as `T`
- Networking: optional `logger: (any LoggerProtocol)?` parameter on `URLSessionNetworkClient.init` (defaults to `nil`, zero overhead); logs outgoing request (method, URL, headers minus Authorization, body size), incoming response (status code, duration, body size), and errors
- Networking: `dispose()` method on `URLSessionNetworkClient`; marks client as disposed, calls `session.invalidateAndCancel()`, and causes subsequent `execute(_:)` calls to throw `NetworkServiceError(code: .cancelled)`
- Analytics: `ConsoleAnalyticsProvider.track(_:)` now injects `session_id` (current session UUID) into every event's enriched metadata before logging; `lastTrackedProperties()` test helper exposes last enriched properties
- CrashReporting: `Breadcrumb` value type with `message`, `metadata`, and `timestamp`; `leaveBreadcrumb(message:metadata:)` and `clearBreadcrumbs()` added to `CrashReporter` protocol; `ConsoleCrashReporter` stores the last 20 breadcrumbs in a circular buffer and includes them in `reportCrash` output; `currentBreadcrumbs()` test helper
- WebSocket: `dispose()` method on `URLSessionWebSocketProvider`; closes connection, cancels all tasks, clears message/binary observers, calls `session.invalidateAndCancel()`, and causes subsequent `connect(to:)` and `send` calls to throw `WebSocketError.notConnected`
- Added `canUseBiometric()` and `authenticateWithBiometric(reason:)` stub methods to `AuthProvider` — returns `false`/`.unauthenticated` with doc comments explaining real platform wiring (Face ID / LAContext)
- Added `CONTRACT_TESTS.md` — canonical set of behaviour assertions every Services implementation must satisfy, organised by module

### Fixed

- README version badge corrected to 1.1.0
- README modules table updated with accurate implementation descriptions

### Changed

- NetworkedRemoteConfigProvider initialiser now accepts optional cacheTtlSeconds (default 3600) for cache TTL control
- `URLSessionNetworkClient.init` gains optional `clock: any BackoffClock` parameter (default `TaskBackoffClock`) for injectable retry delays
- `PlatformDeviceProvider` storage key changed from `"com.syzygy.device.id"` to `"syzygy.device.uuid"`

## [1.0.0] - 2026-09-12

### Added

- NetworkClient protocol and URLSession-backed HTTP client with async/await
- StorageProvider protocol and UserDefaults-backed key-value persistence
- AuthProvider protocol and JWT token storage and refresh stub
- FileProvider protocol and FileManager-backed file I/O
- PushProvider protocol and APNs token registration stub
- DeviceProvider protocol and UIDevice/ProcessInfo device info implementation
- RemoteConfigProvider protocol and in-memory remote config store
- AnalyticsProvider protocol and console analytics event logging stub
- CrashReporter protocol and console crash logging stub
- WebSocketProvider protocol and URLSessionWebSocketTask WebSocket stub

[Unreleased]: https://github.com/Syzygy-Hub/syzygy-services-ios/compare/3.5.7...HEAD
[3.5.7]: https://github.com/Syzygy-Hub/syzygy-services-ios/compare/3.5.0...3.5.7
[3.5.0]: https://github.com/Syzygy-Hub/syzygy-services-ios/compare/3.0.0...3.5.0
[3.0.0]: https://github.com/Syzygy-Hub/syzygy-services-ios/compare/1.2.0...3.0.0
[1.2.0]: https://github.com/Syzygy-Hub/syzygy-services-ios/compare/1.1.0...1.2.0
[1.1.0]: https://github.com/Syzygy-Hub/syzygy-services-ios/releases/tag/1.1.0
[1.0.0]: https://github.com/Syzygy-Hub/syzygy-services-ios/releases/tag/1.0.0
