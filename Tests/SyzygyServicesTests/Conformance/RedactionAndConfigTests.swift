import Testing
import Foundation
@testable import SyzygyServices
@testable import SyzygyServicesTesting
import SyzygyFoundation

@Suite("Redaction and config conformance")
struct RedactionAndConfigTests {

    @Test("redact-keys: matching ignores case, dashes and underscores")
    func redactKeys() {
        let keys = ["Authorization", "X-API-Key", "access_token", "refreshToken", "page"]
        #expect(keys.map(Redaction.isSensitive) == [true, true, true, true, false])
    }

    @Test("URLs: userinfo, query secrets and the fragment are redacted")
    func redactURLs() {
        #expect(Redaction.redactURL("https://bob:pw@h.test/p?page=1&Api_Key=k#access_token=t&x=1")
            == "https://<redacted>@h.test/p?page=1&Api_Key=<redacted>#<redacted>")
        #expect(Redaction.redactText("failed: https://h.test/?token=abc, retry")
            == "failed: https://h.test/?token=<redacted> retry")
    }

    @Test("Analytics properties are redacted when nested")
    func redactNested() {
        let redacted = Redaction.redactValues(
            ["user": ["email": "a@b.c", "plan": "pro"], "list": [["session_id": "s"]]]
        )
        #expect(redacted == [
            "user": ["email": "<redacted>", "plan": "pro"], "list": [["session_id": "<redacted>"]]
        ])
    }

    @Test("Event and screen names are redacted")
    func redactNames() {
        let lines = Locked<[String]>([])
        let analytics = ConsoleAnalyticsProvider()
        analytics.logger = { line in lines.mutate { $0.append(line) } }
        analytics.track(AnalyticsEvent(name: "open https://h.test/?token=s1-secret"))
        analytics.trackScreen("https://h.test/?otp=s2-secret")
        #expect(lines.value.count == 2)
        #expect(!lines.value.joined().contains("-secret"), "\(lines.value)")
    }

    @Test("Crash output redacts messages, metadata, breadcrumbs and error URLs")
    func redactCrashOutput() {
        let lines = Locked<[String]>([])
        let reporter = ConsoleCrashReporter()
        reporter.logger = { line in lines.mutate { $0.append(line) } }
        reporter.leaveBreadcrumb(message: "GET https://h.test/?token=s1-secret", metadata: ["Cookie": "s2-secret"])
        reporter.setMetadata(key: "Set-Cookie", value: "s3-secret")
        reporter.recordError(
            NSError(domain: "d", code: 1, userInfo: ["url": "https://h.test/?password=s4-secret"]),
            metadata: ["client_secret": "s5-secret"]
        )
        reporter.reportCrash(message: "at https://h.test/#id_token=s6-secret", metadata: [:])
        #expect(!lines.value.joined().contains("-secret"), "\(lines.value)")
    }

    @Test("The test doubles keep what they record redacted")
    func doublesRecordRedacted() {
        let analytics = ConsoleAnalyticsProvider()
        analytics.logger = { _ in }
        analytics.track(AnalyticsEvent(name: "e", properties: ["token": "s1", "u": "https://h.test/?pin=s2"]))
        let tracked = analytics.lastTrackedProperties()
        #expect(tracked?["token"] == "<redacted>")
        #expect(tracked?["u"] == "https://h.test/?pin=<redacted>")

        let reporter = ConsoleCrashReporter()
        reporter.logger = { _ in }
        reporter.setMetadata(key: "password", value: "s3")
        reporter.leaveBreadcrumb(message: "GET https://h.test/?otp=s4", metadata: ["Cookie": "s5"])
        #expect(reporter.currentMetadata() == ["password": "<redacted>"])
        #expect(reporter.currentBreadcrumbs().first?.message == "GET https://h.test/?otp=<redacted>")
        #expect(reporter.currentBreadcrumbs().first?.metadata == ["Cookie": "<redacted>"])
    }

    @Test("A secret with a space is hidden everywhere when the text starts with a URL")
    func leadingURLEverywhere() {
        let url = "https://h.test/?token=a b-secret"
        let safe = "https://h.test/?token=<redacted>"
        let lines = Locked<[String]>([])

        let analytics = ConsoleAnalyticsProvider()
        analytics.logger = { line in lines.mutate { $0.append(line) } }
        analytics.track(AnalyticsEvent(name: url, properties: ["u": .string(url), "n": ["l": [.string(url)]]]))
        analytics.trackScreen(url)
        analytics.identify(userId: "u", traits: ["site": .string(url)])

        let reporter = ConsoleCrashReporter()
        reporter.logger = { line in lines.mutate { $0.append(line) } }
        reporter.setMetadata(key: "last_url", value: url)
        reporter.leaveBreadcrumb(message: url, metadata: ["from": url])
        reporter.recordError(TextError(description: url), metadata: ["at": url])
        reporter.reportCrash(message: url, metadata: ["at": url])

        #expect(lines.value.count == 7)
        #expect(!lines.value.joined().contains("-secret"), "\(lines.value)")
        #expect(lines.value.allSatisfy { $0.contains(safe) }, "\(lines.value)")
        #expect(reporter.currentMetadata() == ["last_url": safe])
        #expect(reporter.currentBreadcrumbs().first?.message == safe)
        #expect(reporter.currentBreadcrumbs().first?.metadata == ["from": safe])
    }

    private struct TextError: Error, CustomStringConvertible { let description: String }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("config-types: whole numbers only, no coercion, nested values are harmless")
    func configTypes() async {
        let body = #"{"n":5,"d":1.5,"b":true,"s":"5","w":2.0,"one":1,"o":{"a":[1]},"z":null}"#
        let provider = NetworkedRemoteConfigProvider(
            client: FakeClient { _, _ in FakeClient.ok(body) }, endpoint: "https://h.test/c"
        )
        await provider.fetch()
        #expect(provider.int(forKey: "n") == 5)
        #expect(provider.double(forKey: "d") == 1.5)
        #expect(provider.double(forKey: "n") == 5)
        #expect(provider.bool(forKey: "b") == true)
        #expect(provider.int(forKey: "s") == nil)
        #expect(provider.int(forKey: "d") == nil)
        #expect(provider.int(forKey: "w") == 2)
        #expect(provider.int(forKey: "b") == nil)
        #expect(provider.bool(forKey: "one") == nil)
        #expect(provider.int(forKey: "o") == nil && provider.string(forKey: "z") == nil)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("Values are exactly the defaults plus the latest response")
    func configReplacesPreviousValues() async {
        let client = FakeClient { _, number in
            FakeClient.ok(number == 1 ? #"{"kept":1,"removed":2,"limit":3}"# : #"{"kept":4,"limit":null}"#)
        }
        let provider = NetworkedRemoteConfigProvider(
            client: client, endpoint: "https://h.test/c", defaults: ["limit": 10], cacheTtlSeconds: 0
        )
        await provider.fetch()
        #expect(provider.int(forKey: "removed") == 2 && provider.int(forKey: "limit") == 3)
        await provider.fetch()
        #expect(provider.int(forKey: "kept") == 4)
        #expect(provider.int(forKey: "removed") == nil)
        #expect(provider.int(forKey: "limit") == 10)
    }

    @available(iOS 13.0, macOS 10.15, tvOS 13.0, watchOS 6.0, *)
    @Test("A failed, non-2xx or non-object fetch keeps the previous values and lastFetchDate")
    func configFailureKeepsValues() async {
        let client = FakeClient { _, number in
            switch number {
            case 1: return FakeClient.ok(#"{"n":1}"#)
            case 2: return FakeClient.ok("[1]")
            case 3: return NetworkResponse(statusCode: 500, data: Data(#"{"n":9}"#.utf8), headers: [:])
            default: throw URLError(.timedOut)
            }
        }
        let provider = NetworkedRemoteConfigProvider(client: client, endpoint: "https://h.test/c", cacheTtlSeconds: 0)
        await provider.fetch()
        let fetched = provider.lastFetchDate
        for _ in 0..<3 { await provider.fetch() }
        #expect(provider.int(forKey: "n") == 1)
        #expect(provider.lastFetchDate == fetched)
        #expect(client.requests.count == 4)
    }
}
