import Testing
import Foundation
@testable import SyzygyServices

@Suite("Redaction 3.5.7", .serialized)
struct RedactionTimingTests {

    private static func long(_ unit: String) -> String {
        String(String(repeating: unit, count: 100_000 / unit.count + 1).prefix(100_000))
    }

    private static let inputs: [(name: String, text: String)] = [
        ("a", long("a")), ("a?", long("a?")), ("?a", long("?a")), ("a://", long("a://")), ("@", long("@")),
        ("https:// and letters", "https://" + long("a")), ("letters and ://", long("a") + "://x"),
        ("many URLs", long("https://h.test/?token=t ")),
        ("fragment ?a=", "https://h/#" + long("?a=")), ("fragment &?", "https://h/#" + long("&?"))
    ]

    @Test("100,000 characters are redacted in under a second", arguments: inputs.map(\.name))
    func linearTime(name: String) throws {
        let text = try #require(Self.inputs.first { $0.name == name }).text
        for (function, redact) in [("redactText", Redaction.redactText), ("redactURL", Redaction.redactURL)] {
            let elapsed = ContinuousClock().measure { _ = redact(text) }
            print("redaction timing: \(function) \(name): \(elapsed)")
            #expect(elapsed < .seconds(1), "\(function) \(name): \(elapsed)")
        }
    }

    @Test("The added keys are sensitive, in any spelling")
    func addedKeys() {
        let keys = [
            "passwd", "pwd", "passcode", "PIN", "otp", "api_secret", "apiToken", "auth-token", "sessionToken",
            "bearer_token", "privateToken", "private_key", "secretKey", "SecretAccessKey", "access_key",
            "csrfToken", "X-CSRF-Token", "X-Auth-Token", "deviceToken", "push_token", "fcmToken",
            "code_verifier", "client_assertion", "assertion", "X-Goog-Api-Key", "Subscription-Key",
            "Ocp-Apim-Subscription-Key", "signature", "X-Amz-Signature", "X-Amz-Security-Token",
            "X-Amz-Credential", "cardNumber", "credit_card", "cvv", "cvc", "SSN"
        ]
        #expect(keys.filter { !Redaction.isSensitive($0) } == [])
        #expect(!Redaction.isSensitive("pinned") && !Redaction.isSensitive("page"))
    }

    @Test("key and sig are hidden as URL parameters only")
    func parameterOnlyKeys() {
        #expect(Redaction.redactURL("https://h.test/p?key=1&Sig=2&monkey=3#key=4")
            == "https://h.test/p?key=<redacted>&Sig=<redacted>&monkey=3#key=<redacted>")
        #expect(Redaction.redactMap(["key": "1", "sig": "2"]) == ["key": "1", "sig": "2"])
    }

    @Test("Secrets after a ? inside a fragment are hidden", arguments: [
        ("https://h/#/cb?token=x", "https://h/#/cb?token=<redacted>"),
        ("https://h/#/cb?page=2&key=k&sig=s", "https://h/#/cb?page=2&key=<redacted>&sig=<redacted>"),
        ("https://h/#/cb?key=k", "https://h/#/cb?key=<redacted>"),
        ("https://h/#/a?x=1?Sig=s&y=2", "https://h/#/a?x=1?Sig=<redacted>&y=2"),
        ("https://h/?page=1#/cb?access_token=t", "https://h/?page=1#/cb?access_token=<redacted>"),
        ("https://h/#token=ab?cd&x=1", "https://h/#token=<redacted>&x=1"),
        ("https://h/#/cb?monkey=1", "https://h/#/cb?monkey=1")
    ])
    func fragmentQuery(input: String, expected: String) {
        #expect(Redaction.redactURL(input) == expected)
        #expect(Redaction.redactText("at \(input) now") == "at \(expected) now")
    }

    @Test("URLs are found in text as before", arguments: [
        ("see 1abc://h/?pwd=x now", "see 1abc://h/?pwd=<redacted> now"),
        ("(wss://u:p@h/?otp=1)", "(wss://<redacted>@h/?otp=<redacted>"),
        ("\"https://h/?pin=1\" and <http://h/?cvv=2>", "\"https://h/?pin=<redacted>\" and <http://h/?cvv=<redacted>>"),
        ("://h/?pin=1 and 1://h?pin=1 and a:// b", "://h/?pin=1 and 1://h?pin=1 and a:// b"),
        ("héllo https://h/é?ssn=é, ok", "héllo https://h/é?ssn=<redacted>, ok")
    ])
    func urlsInText(input: String, expected: String) {
        #expect(Redaction.redactText(input) == expected)
    }
}
