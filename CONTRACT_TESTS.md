# Syzygy Services — Contract Tests Reference

The behaviour assertions covered by this repo's test suite (`Tests/SyzygyServicesTests`).
Every entry below is the name of a test that exists. Shared cross-platform cases live in the Hub's
`engineering/conformance/services.json`.

Keychain tests are skipped where the Keychain is unavailable (SwiftPM tests on the iOS Simulator);
they run on macOS.


## AnalyticsProvider

- track event does not throw
- identify stores userId in user properties
- reset clears user properties and generates new sessionId
- trackScreen emits screen_view event
- sessionId is non-nil and UUID format on init
- session_id is injected into every tracked event's metadata
- identify does not log userId in plain text
- session_id changes after reset() and new events carry the new session_id

## AuthProvider

- refresh-form: the request is a form POST with the refresh grant
- Form fields are percent-encoded; client_id and extras follow; extras cannot override
- JSON encoding sends the same fields
- refresh-keeps-token: a response without refresh_token keeps the old one and the whole token is saved
- expires_in accepts numbers and numeric strings, not booleans
- refresh-401 and 400 delete the token and sign out
- refresh-offline: an expired token is kept and the state is expired
- refresh-503, 408 and 429 keep a valid token
- A non-2xx or unreadable response is never success
- refresh-single-flight: concurrent calls share one request and result
- refresh-signout: signing out discards the result and refresh throws cancelled
- authenticate() during a refresh wins over its result
- No refresh token or no config throws and changes nothing
- refresh() waits for the stored token to be restored
- signOut() or authenticate() before restore finishes wins over the stored value
- A failed restore read is retried by the next restore()
- Writes keep call order and a failed write keeps the in-memory state
- statePublisher emits each change and signOut() twice is harmless
- Biometrics use the injected authenticator; unavailable means false
- jwt-base64url: exp is read with and without padding

## RedactionAndConfig

- redact-keys: matching ignores case, dashes and underscores
- URLs: userinfo, query secrets and the fragment are redacted
- Analytics properties are redacted when nested
- Crash output redacts messages, metadata, breadcrumbs and error URLs
- config-types: whole numbers only, no coercion, nested values are harmless
- Values are exactly the defaults plus the latest response
- A failed, non-2xx or non-object fetch keeps the previous values and lastFetchDate

## ContractCompliance

- URLSessionNetworkClient conforms to NetworkClientProtocol and can be instantiated
- UserDefaultsStorageProvider conforms to StorageProvider and round-trips a value
- KeychainStorageProvider conforms to StorageProvider and can be instantiated
- SyzygyAuthProvider conforms to AuthProvider protocol and can be instantiated
- FileManagerFileProvider conforms to FileProvider and temporaryDirectory is non-empty
- SyzygyPushProvider conforms to PushProvider and deviceToken is nil before registration
- PlatformDeviceProvider conforms to DeviceProvider and primary properties are non-empty
- NetworkedRemoteConfigProvider conforms to RemoteConfigProvider and can be instantiated
- InMemoryRemoteConfigProvider conforms to RemoteConfigProvider
- ConsoleAnalyticsProvider conforms to AnalyticsProvider and track() does not throw
- ConsoleCrashReporter conforms to CrashReporter and recordError does not throw
- URLSessionWebSocketProvider conforms to WebSocketProvider and initial state is disconnected

## CrashReporter

- recordError logs without throwing
- reportCrash stubs without terminating process
- setMetadata stores key-value pair
- setUserContext stores userId and email
- userContext is nil before setUserContext
- leaveBreadcrumb stores breadcrumb with message and metadata
- leaveBreadcrumb with nil metadata stores empty metadata
- circular buffer caps at 20 breadcrumbs
- clearBreadcrumbs removes all stored breadcrumbs
- breadcrumbs are included in reportCrash output (does not crash)
- setUserContext does not log userId or email in plain text

## DeviceProvider

- platform is always 'ios'
- osVersion is non-empty
- deviceId is a persistent UUID-format string
- isSimulator returns true in test environment
- systemName is non-empty
- deviceId is consistent across multiple calls on the same provider
- deviceId persists across provider re-instantiation using same storage

## FileProvider

- write/read round-trips data
- exists returns true after write, false after delete
- move renames file
- copy duplicates file content
- temporaryDirectory is non-empty and exists
- createDirectory creates nested path

## AuthenticatedNetworkClient

- authz-allowed, authz-other, authz-http, authz-wildcard, authz-suffix: only allowed https hosts
- A caller's Authorization header is kept and its 401 does not refresh
- authz-401: one refresh, one resend for any method, second 401 thrown
- A 401 response from a custom base client is handled like a thrown one
- A token that already changed is used without another refresh
- An expired token is refreshed before sending
- When the refresh fails the original 401 is thrown
- dispose() stops the wrapper but not the app's base client

## NetworkClient

- Successful GET returns 200 response with data
- 404 response throws NetworkServiceError with notFound code
- 401 response throws unauthenticated error
- Interceptor adapt is called before request
- POST request sends correct HTTP method
- Timeout error maps to SyzygyErrorCode.timeout
- Logger records request message on successful call
- Logger records response message on success
- Logger records error message on failure
- Authorization header is stripped from request log
- Lowercase authorization header value is redacted from log
- Cookie header value is redacted from log
- X-Api-Key header value is redacted from log
- X-Custom-Header value is NOT redacted from log
- 10 concurrent requests all complete without crash
- dispose() called twice does not throw
- execute throws after dispose()

## RetryIntegration

- Client retries correct number of times on 5xx failure
- Client retries on NSURLErrorNetworkConnectionLost
- Succeeds when server recovers on second attempt
- Succeeds when server recovers on third attempt
- Does not retry beyond maxRetries ceiling
- maxRetries=0 disables retry — only one request sent
- Client does not retry on 4xx client errors
- Timed out request does not retry beyond ceiling
- No delay is recorded when the first request succeeds
- One delay recorded for a single retry within [0, 500 ms] range
- Two delays recorded for two retries within jitter ranges
- Three delays recorded for maxRetries=3 exhausted within jitter ranges
- MockBackoffClock tests run without real wall-clock delay
- No delay is recorded for non-retryable 4xx errors

## SocketNetwork

- retry-get, retry-post, retry-post-key, retry-zero: attempts depend on method, key and maxRetries
- http-422, retry-501: a final non-2xx throws with its code, status, headers and body
- A numeric Retry-After is used, capped at 8 seconds
- timeoutSeconds covers a body that never finishes
- Task cancellation throws CancellationError and is not retried
- dispose() cancels in-flight requests and leaves the app's session usable
- Authorization is dropped on a redirect to another origin and kept on the same one
- The default refresh client sends the documented bytes
- The refresh POST never follows a redirect and keeps the token
- Logs redact headers and URL secrets and never include bodies

## StorageProvider

- UserDefaults: round-trip, default value, remove and type mismatch
- UserDefaults clear() removes only what the provider wrote
- Keychain: round-trip, overwrite, remove and type mismatch
- Keychain clear() removes only its service and keeps the device ID
- Keychain default accessibility is AfterFirstUnlockThisDeviceOnly

## PushProvider

- push-apns: alert, route and non-string values
- push-fcm: notification plus data
- Flat maps, string alerts and JSON text values
- Malformed input never crashes
- push-cold-tap: the latest early tap is delivered once to the first listener
- Listeners receive until they cancel
- Token listeners hear changes and unregister(), not an unchanged token
- The token is persisted, restored and forgotten by unregister()
- The app can supply the permission request

## RemoteConfigProvider

- string value round-trips
- bool value round-trips
- int and double value round-trips
- missing key returns nil
- lastFetchDate is set after fetch
- setValue overrides existing value
- First fetch hits network and sets lastFetchDate
- Cache hit: second fetch within TTL does not hit network
- Cache miss: fetch after TTL expiry hits network again
- cacheTtlSeconds default is 3600

## WebSocketProvider

- connect() completes when open; text and binary round-trip
- connect() throws when the handshake is rejected or nothing listens
- ws-disconnect: stays disconnected, never reconnects, streams stay open
- An unexpected drop reconnects; the attempt counter resets after each success
- Gives up after three failed reconnects and ends disconnected
- Concurrent connect() calls open one socket
- A connection to another URL replaces the old one and ignores its events
- disconnect() and cancellation end a pending connect()
- The header provider is called for every attempt
- Heartbeat pings keep a healthy connection open
- After dispose(): connect and send throw, and the app's session is not invalidated
