import Testing
import Foundation
@testable import SyzygyServices
import SyzygyFoundation

@Suite("PushProvider")
struct PushProviderTests {

    @Test("push-apns: alert, route and non-string values")
    func apns() {
        let payload = NotificationPayload.parse(["aps": ["alert": ["title": "T", "body": "B"]], "route": "/a", "n": 1])
        #expect(payload == NotificationPayload(title: "T", body: "B", data: ["route": "/a", "n": "1"]))
        #expect(payload.route == "/a")
    }

    @Test("push-fcm: notification plus data")
    func fcm() {
        let payload = NotificationPayload.parse(
            ["notification": ["title": "T", "body": "B"], "data": ["deeplink": "app://x"]]
        )
        #expect(payload.title == "T" && payload.body == "B")
        #expect(payload.route == "app://x")
    }

    @Test("Flat maps, string alerts and JSON text values")
    func flatAndValues() {
        let flat = NotificationPayload.parse(
            ["title": "T", "url": "u", "route": "", "ok": true, "o": ["b": 2, "a": [1.5]], "z": NSNull()]
        )
        #expect(flat.title == "T" && flat.body == nil)
        #expect(flat.route == "u")
        #expect(flat.data == ["url": "u", "route": "", "ok": "true", "o": #"{"a":[1.5],"b":2}"#, "z": "null"])
        #expect(NotificationPayload.parse(["aps": ["alert": "hello"]]).body == "hello")
    }

    @Test("Malformed input never crashes")
    func malformed() {
        let inputs: [[AnyHashable: Any]] = [
            [:], ["aps": 5], ["aps": ["alert": 5]], ["notification": "x", "data": [1]],
            [1: "x", "nan": Double.nan, "when": Date(), "bad": [Date()]]
        ]
        for raw in inputs {
            let payload = NotificationPayload.parse(raw)
            #expect(payload.title == nil && payload.body == nil)
        }
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("push-cold-tap: the latest early tap is delivered once to the first listener")
    func coldTap() {
        let push = SyzygyPushProvider()
        push.handleNotificationTap(["route": "/old"])
        push.handleNotificationTap(["route": "/new"])
        let first = Locked<[String?]>([])
        let second = Locked<[String?]>([])
        push.onNotificationTap { payload in first.mutate { $0.append(payload.route) } }
        push.onNotificationTap { payload in second.mutate { $0.append(payload.route) } }
        #expect(first.value == ["/new"])
        #expect(second.value.isEmpty)
        push.handleNotificationTap(["route": "/live"])
        #expect(first.value == ["/new", "/live"])
        #expect(second.value == ["/live"])
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Listeners receive until they cancel")
    func unsubscribe() {
        let push = SyzygyPushProvider()
        let received = Locked(0)
        let tokens = Locked<[String]>([])
        let first = push.onNotification { _ in received.mutate { $0 += 1 } }
        let second = push.onToken { token in tokens.mutate { $0.append(token ?? "nil") } }
        push.handleNotification([:])
        push.registerToken(Data([0xDE, 0xAD]))
        first.cancel()
        second.cancel()
        push.handleNotification([:])
        push.registerToken("fcm-token")
        #expect(received.value == 1)
        #expect(tokens.value == ["dead"])
        #expect(push.deviceToken == "fcm-token")
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Token listeners hear changes and unregister(), not an unchanged token")
    func tokenListener() {
        let push = SyzygyPushProvider()
        let tokens = Locked<[String?]>([])
        push.onToken { token in tokens.mutate { $0.append(token) } }
        push.registerToken("t1")
        push.registerToken("t1")
        push.registerToken("t2")
        push.unregister()
        push.registerToken("t2")
        #expect(tokens.value == ["t1", "t2", nil, "t2"])
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("The token is persisted, restored and forgotten by unregister()")
    func tokenPersistence() async throws {
        let storage = TestStorage()
        let push = SyzygyPushProvider(storage: storage)
        push.registerToken("t1")
        await push.waitForPendingWrites()
        let relaunched = SyzygyPushProvider(storage: storage)
        await relaunched.restore()
        #expect(relaunched.deviceToken == "t1")
        relaunched.unregister()
        #expect(relaunched.deviceToken == nil)
        await relaunched.waitForPendingWrites()
        let again = SyzygyPushProvider(storage: storage)
        await again.restore()
        #expect(again.deviceToken == nil)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("The app can supply the permission request")
    func customPermission() async {
        #expect(await SyzygyPushProvider(permission: { true }).requestPermission())
        #expect(!(await SyzygyPushProvider(permission: { false }).requestPermission()))
    }
}
