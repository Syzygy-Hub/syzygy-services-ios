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
        ("fragment", "https://h/#" + long("?a=")), ("query ?;", "https://h/?" + long("?a;")),
        ("query names", "https://h/?" + long(";a=")),
        ("token and spaces", "https://h.test/?token=" + long(" ")),
        ("repeated https://", long("https://")), ("repeated https:// and spaces", long("https:// ")),
        ("white space", long(" ")), ("white space and a URL", long(" ") + "https://h.test/?token=a b")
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

    @Test("key and sig are hidden as URL query parameters only")
    func parameterOnlyKeys() {
        #expect(Redaction.redactURL("https://h.test/p?key=1&Sig=2&monkey=3#key=4")
            == "https://h.test/p?key=<redacted>&Sig=<redacted>&monkey=3#<redacted>")
        #expect(Redaction.redactMap(["key": "1", "sig": "2"]) == ["key": "1", "sig": "2"])
    }

    /// The pairs every platform tests, from the 3.5.7 specification.
    private static let sharedPairs: [(String, String)] = [
        ("https://user:pw@h.test/p", "https://<redacted>@h.test/p"),
        ("https://a@b@h.test/", "https://<redacted>@h.test/"),
        ("https://h.test/a@b?x=1", "https://h.test/a@b?x=1"),
        ("https://h.test?email=a@b.com", "https://h.test?email=<redacted>"),
        ("https://h.test/p?token=abc&page=2", "https://h.test/p?token=<redacted>&page=2"),
        ("https://h.test/p?ids=1,2&key=k1&sig=s1", "https://h.test/p?ids=1,2&key=<redacted>&sig=<redacted>"),
        ("https://h.test/p?a=1;token=x", "https://h.test/p?a=1;token=<redacted>"),
        ("https://h.test/p?access%5Ftoken=x", "https://h.test/p?access%5Ftoken=<redacted>"),
        ("https://h.test/p?q=a+b&flag", "https://h.test/p?q=a+b&flag"),
        ("https://h.test/#/cb?token=x", "https://h.test/#<redacted>"),
        ("https://h.test/#", "https://h.test/#"),
        ("Failed GET https://h.test/p?api_key=abc (500)", "Failed GET https://h.test/p?api_key=<redacted> (500)"),
        ("\"https://h.test/p?password=a,b}c\" done", "\"https://h.test/p?password=<redacted>\" done"),
        (
            "from https://a.test/?otp=1 to wss://u@b.test/x",
            "from https://a.test/?otp=<redacted> to wss://<redacted>@b.test/x"
        ),
        ("1https://h.test/?token=x", "1https://h.test/?token=<redacted>"),
        ("no url: token=abc", "no url: token=abc"),
        ("https://h.test/p?token=<redacted>", "https://h.test/p?token=<redacted>")
    ]

    @Test("Every platform gives these outputs", arguments: sharedPairs)
    func shared(input: String, expected: String) {
        #expect(Redaction.redactText(input) == expected)
        #expect(Redaction.redact(key: "note", value: input) == expected)
        if input.hasPrefix("https://") { #expect(Redaction.redactURL(input) == expected) }
    }

    @Test("A combining mark cannot hide a separator")
    func combiningMarks() {
        #expect(Redaction.redactURL("https://h/?token=\u{301}x#\u{301}y")
            == "https://h/?token=<redacted>#<redacted>")
    }

    @Test("redactURL treats the whole string as one URL", arguments: [
        ("https://h.test/p?password=correct horse", "https://h.test/p?password=<redacted>"),
        ("https://h.test/p?password=a\"b'c", "https://h.test/p?password=<redacted>"),
        ("https://h.test/p?token=<redacted>", "https://h.test/p?token=<redacted>"),
        ("https://<redacted>@h.test/p#<redacted>", "https://<redacted>@h.test/p#<redacted>")
    ])
    func wholeURL(input: String, expected: String) {
        #expect(Redaction.redactURL(input) == expected)
    }

    @Test("An existing placeholder is left as it is", arguments: [
        "https://<redacted>@h.test/p?key=<redacted>&page=2 done",
        "see https://h.test/#<redacted>",
        "see https://h.test/p?token=<redacted> and <redacted>"
    ])
    func alreadyRedacted(text: String) {
        #expect(Redaction.redactText(text) == text)
    }

    @Test("URLs are found in text as before", arguments: [
        ("see 1abc://h/?pwd=x now", "see 1abc://h/?pwd=<redacted> now"),
        ("(wss://u:p@h/?otp=1)", "(wss://<redacted>@h/?otp=<redacted>"),
        ("\"https://h/?pin=1\" and <http://h/?cvv=2>", "\"https://h/?pin=<redacted>\" and <http://h/?cvv=<redacted>>"),
        ("://h/?pin=1 and 1://h?pin=1 and a:// b", "://h/?pin=1 and 1://h?pin=1 and a:// b"),
        ("héllo https://h/é?ssn=é, ok", "héllo https://h/é?ssn=<redacted> ok")
    ])
    func urlsInText(input: String, expected: String) {
        #expect(Redaction.redactText(input) == expected)
    }

    /// Strings that start with a URL: the pairs every platform tests, from step 8 of the specification.
    private static let leadingURLPairs: [(String, String)] = [
        ("https://h.test/p?password=correct horse", "https://h.test/p?password=<redacted>"),
        ("https://h.test/p?password=a b&page=2", "https://h.test/p?password=<redacted>&page=2"),
        ("https://user:my pass@h.test/p", "https://<redacted>@h.test/p"),
        ("https://a.test/x then https://u:p@b.test/y", "https://a.test/x then https://<redacted>@b.test/y"),
        ("https://h.test/p?page=2 returned 500", "https://h.test/p?page=2 returned 500"),
        ("  https://h.test/?token=a b", "  https://h.test/?token=<redacted>")
    ]

    @Test("Text that starts with a URL is redacted as one URL", arguments: leadingURLPairs)
    func leadingURL(input: String, expected: String) {
        #expect(Redaction.redactText(input) == expected)
        #expect(Redaction.redactText(expected) == expected)
        #expect(Redaction.redactMap(["X-Note": input]) == ["X-Note": expected])
        #expect(Redaction.redactValues(["a": .list([.object(["b": .string(input)])])])
            == ["a": .list([.object(["b": .string(expected)])])])
    }

    @Test("Only text that starts with a URL is treated as one", arguments: [
        ("GET https://h.test/?token=a b", "GET https://h.test/?token=<redacted> b"),
        ("1https://h.test/?token=a b", "1https://h.test/?token=<redacted> b"),
        ("\"https://h.test/?token=a b", "\"https://h.test/?token=<redacted> b"),
        ("\n\thttps://h.test/?token=a \"b", "\n\thttps://h.test/?token=<redacted>"),
        ("a b://h.test/?token=a b", "a b://h.test/?token=<redacted> b"),
        ("   ", "   "), ("", "")
    ])
    func notLeading(input: String, expected: String) {
        #expect(Redaction.redactText(input) == expected)
    }
}
