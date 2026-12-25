import XCTest
@testable import RoamiePocket

final class LogicTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/London")!
        return c
    }
    private func date(_ text: String) -> Date { When.parse(text, calendar: calendar)! }

    func testRelativeTimes() {
        let now = date("2026-12-25 12:00")
        XCTAssertEqual(When.parse("in 10m", now: now), now.addingTimeInterval(600))
        XCTAssertEqual(When.parse("in 1h 30m", now: now), now.addingTimeInterval(5400))
        XCTAssertEqual(When.parse("2 days", now: now), now.addingTimeInterval(172_800))
        XCTAssertNil(When.parse(""))
        XCTAssertNil(When.parse("banana"))
    }

    func testDateOnlyMeansTenInTheMorning() {
        XCTAssertEqual(date("2026-12-31"), date("2026-12-31 10:00"))
        XCTAssertEqual(date("2026-12-31T09:15"), date("2026-12-31 09:15"))
    }

    func testRepeats() {
        // Friday 25 December 2026; the next weekday is Monday 28.
        let start = date("2026-12-25 09:00")
        XCTAssertEqual(Repeat.weekdays.next(from: start, after: start, calendar: calendar), date("2026-12-28 09:00"))
        XCTAssertEqual(Repeat.daily.next(from: start, after: date("2026-12-27 10:00"), calendar: calendar), date("2026-12-28 09:00"))
        // Months step from the original day, so the 31st comes back after a short month.
        let end = date("2027-01-31 09:00")
        XCTAssertEqual(Repeat.monthly.next(from: end, after: date("2027-03-01 00:00"), calendar: calendar), date("2027-03-31 09:00"))
        // 9:00 stays 9:00 when the clocks change on 28 March 2027.
        XCTAssertEqual(Repeat.daily.next(from: date("2027-03-27 09:00"), after: date("2027-03-27 12:00"), calendar: calendar), date("2027-03-28 09:00"))
    }

    func testSecretsAreCaught() {
        XCTAssertTrue(Triage.isSecret("Your verification code is 482 913"))
        XCTAssertTrue(Triage.isSecret("123456 is your OTP"))
        XCTAssertFalse(Triage.isSecret("Dinner at 7? I booked for 4"))
        XCTAssertFalse(Triage.isSecret("Call me on 07700 900123"))
    }

    func testTriage() {
        XCTAssertEqual(Triage.judge(app: "WhatsApp", title: "Sam", message: "Can you call me? It's urgent", people: []),
                       Verdict(urgency: .high, needsReply: true))
        XCTAssertEqual(Triage.judge(app: "Shop", title: "Shop", message: "50% off today", people: []),
                       Verdict(urgency: .low, needsReply: false))
        XCTAssertEqual(Triage.judge(app: "WhatsApp", title: "Mum", message: "Home now", people: ["mum"]),
                       Verdict(urgency: .high, needsReply: false))
        XCTAssertEqual(Triage.judge(app: "Phone", title: "Missed call", message: "", people: []),
                       Verdict(urgency: .high, needsReply: true))
    }

    func testWhatsAppExport() {
        let chat = "[25/12/2026, 14:03:22] Sam: Hi\nsecond line\n\u{200E}[25/12/2026, 14:04:00] Alex: Yo: ok\n26/12/2026, 09:00 - Sam: Android"
        let lines = WhatsAppExport.parse(chat)
        XCTAssertEqual(lines.map(\.sender), ["Sam", "Alex", "Sam"])
        XCTAssertEqual(lines[0].text, "Hi\nsecond line")
        XCTAssertEqual(lines[1].text, "Yo: ok")
    }

    func testDraftLinks() {
        XCTAssertEqual(Draft.whatsApp(number: "07700 900123", text: "a&b c", countryCode: "44")?.absoluteString,
                       "https://wa.me/447700900123?text=a%26b%20c")
        XCTAssertEqual(Draft.whatsApp(number: "+1 (555) 010-0199", text: "hi", countryCode: "44")?.absoluteString,
                       "https://wa.me/15550100199?text=hi")
        XCTAssertEqual(Draft.whatsApp(number: "07700 900123", text: "hi", countryCode: "")?.absoluteString, "whatsapp://send?text=hi")
        XCTAssertEqual(Draft.call(number: "+44 7700 900123")?.absoluteString, "tel:+447700900123")
    }

    func testClashes() {
        let a = EventLite(title: "A", start: date("2026-12-25 09:00"), end: date("2026-12-25 10:00"), allDay: false, place: "")
        let b = EventLite(title: "B", start: date("2026-12-25 09:30"), end: date("2026-12-25 11:00"), allDay: false, place: "")
        let c = EventLite(title: "C", start: date("2026-12-25 11:00"), end: date("2026-12-25 12:00"), allDay: false, place: "")
        XCTAssertEqual(Brief.clashes([c, b, a]).count, 1)
    }

    func testRouting() {
        XCTAssertTrue(Route.isPrivate("what did Sam say on WhatsApp"))
        XCTAssertTrue(Route.isHeavy("research the best laptops"))
        XCTAssertTrue(Route.groups("what's on my calendar tomorrow").contains(.calendar))
        XCTAssertFalse(Route.groups("what's on my calendar tomorrow").contains(.phone))
        XCTAssertEqual(Route.groups("hmm"), [.memory, .calendar, .messages, .people, .phone])
    }

    // MARK: Choosing an AI

    func testWhoAnswers() {
        func order(_ choice: BrainChoice, ok: Bool = true, local: Bool = true, heavy: Bool = false) -> [Answerer] {
            Route.order(choice, online: choice.provider ?? .gemini, onlineOK: ok, localOK: local, isHeavy: heavy)
        }
        XCTAssertEqual(order(.apple, heavy: true), [.apple])
        XCTAssertEqual(order(.apple, local: false), [])
        XCTAssertEqual(order(.claude), [.online(.claude), .apple])
        XCTAssertEqual(order(.chatGPT, ok: false), [.apple])
        XCTAssertEqual(order(.auto), [.apple, .online(.gemini)])
        XCTAssertEqual(order(.auto, heavy: true), [.online(.gemini), .apple])
        XCTAssertEqual(order(.auto, local: false), [.online(.gemini)])
    }

    @MainActor
    func testCapturedTextCannotTeachFacts() {
        XCTAssertFalse(Toolkit.withCapturedText.contains("save_fact"))
        XCTAssertTrue(Toolkit.withCapturedText.isSubset(of: Toolkit.specs.map(\.name)))
    }

    func testEveryOnlineAICanBeChosen() {
        for provider in Provider.allCases { XCTAssertEqual(BrainChoice(rawValue: provider.rawValue)?.provider, provider) }
        XCTAssertNil(BrainChoice.apple.provider)
        XCTAssertNil(BrainChoice.auto.provider)
    }

    func testOlderSettingsStillLoad() throws {
        let old = Data(#"{"name":"Sam","brain":"onDevice","cloudModel":"x","cloudMayReadPrivate":true,"briefHour":6}"#.utf8)
        let settings = try JSONDecoder().decode(Settings.self, from: old)
        XCTAssertEqual(settings.name, "Sam")
        XCTAssertEqual(settings.briefHour, 6)
        XCTAssertEqual(settings.brain, .apple)
        XCTAssertTrue(settings.mayReadPrivate.isEmpty)
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings)), settings)
    }

    func testModelNames() {
        var settings = Settings()
        XCTAssertEqual(settings.model(for: .gemini), Provider.gemini.defaultModel)
        settings.models["gemini"] = " my-model "
        XCTAssertEqual(settings.model(for: .gemini), "my-model")
        XCTAssertEqual(settings.model(for: .claude), Provider.claude.defaultModel)
    }

    func testCloudErrors() {
        let gemini = Data(#"[{"error":{"code":400,"message":"bad","details":[{"reason":"API_KEY_INVALID"}]}}]"#.utf8)
        XCTAssertTrue(CloudError.from(gemini, status: 400, provider: .gemini).badKey)
        XCTAssertFalse(CloudError.from(gemini, status: 400, provider: .gemini).mayBeWebSearch)
        let limit = Data(#"{"error":{"code":"subscription_sharing_usage_limit_exceeded","message":"x"}}"#.utf8)
        XCTAssertFalse(CloudError.from(limit, status: 429, provider: .chatGPT).mayBeWebSearch)
        XCTAssertTrue(CloudError(provider: .gemini, status: 429).mayBeWebSearch)
        XCTAssertFalse(CloudError(provider: .claude, status: 400).mayBeWebSearch)
    }

    // MARK: ChatGPT sign-in

    func testSignInAnswerMustMatchTheRequest() {
        let good = "GET /auth/callback?code=a%2Fb&state=s1&client_id=oaiapp_1 HTTP/1.1"
        XCTAssertEqual(SignIn.callback(requestLine: good, state: "s1")?["code"], "a/b")
        XCTAssertNil(SignIn.callback(requestLine: good, state: "other"))
        XCTAssertNil(SignIn.callback(requestLine: "GET /favicon.ico?state=s1 HTTP/1.1", state: "s1"))
        XCTAssertNil(SignIn.callback(requestLine: "", state: "s1"))
    }

    func testSignInEncoding() {
        // The worked example in RFC 7636.
        XCTAssertEqual(SignIn.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertEqual(SignIn.form([("a", "x y+z&=/"), ("b", "1")]), "a=x%20y%2Bz%26%3D%2F&b=1")
        let bytes = Data([0xFB, 0xFF, 0x00, 0x01])
        XCTAssertEqual(SignIn.data(base64URL: SignIn.base64URL(bytes)), bytes)
    }

    func testRSAKeyLayoutMatchesOpenSSL() {
        // A throwaway public key; the expected bytes come from openssl.
        let modulus = SignIn.data(base64URL: "nW6wPaI9PKsaw0R2AxfXrKSD5N1odZTx3mUxx-NK-3ai-3j9oOIAMgG8ItQgboilnRHQM_X-scCfOyfGCkhj7MDxgVqQHR_1g5o0vBt3P4FpkQv1StrGaFxxMWLBKHRcrKXvIfDqSDfFVtwqbUWidsRqsPmQ02L8hK16DSxt3OFLb831OP7o0HmleiocHsOkrdnets4NncsxztZGPrtqykAiUhBtf8rbENbtjJ_gNapbf368gWus8krLU7HzCiPrTVsXWbBohBlFuvKTTccKx01uaTXegT1SFBzzNYxNcpGR_Q8Pl2hxXsNz-f8cYP4xN9z-yHCraZCuos_ooB8wRQ")!
        XCTAssertEqual(SignIn.base64URL(SignIn.rsaKey(modulus: modulus, exponent: Data([1, 0, 1]))),
                       "MIIBCgKCAQEAnW6wPaI9PKsaw0R2AxfXrKSD5N1odZTx3mUxx-NK-3ai-3j9oOIAMgG8ItQgboilnRHQM_X-scCfOyfGCkhj7MDxgVqQHR_1g5o0vBt3P4FpkQv1StrGaFxxMWLBKHRcrKXvIfDqSDfFVtwqbUWidsRqsPmQ02L8hK16DSxt3OFLb831OP7o0HmleiocHsOkrdnets4NncsxztZGPrtqykAiUhBtf8rbENbtjJ_gNapbf368gWus8krLU7HzCiPrTVsXWbBohBlFuvKTTccKx01uaTXegT1SFBzzNYxNcpGR_Q8Pl2hxXsNz-f8cYP4xN9z-yHCraZCuos_ooB8wRQIDAQAB")
    }

    func testIDTokenClaims() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let good: [String: Any] = ["iss": "https://auth.openai.com", "aud": "app", "nonce": "n", "exp": Double(1_000_100), "sub": "me"]
        func check(_ changes: [String: Any]) -> String? {
            SignIn.subject(claims: good.merging(changes) { $1 }, clientID: "app", nonce: "n", now: now)
        }
        XCTAssertEqual(check([:]), "me")
        XCTAssertEqual(check(["aud": ["x", "app"]]), "me")
        XCTAssertNil(check(["aud": "x"]))
        XCTAssertNil(check(["iss": "https://example.com"]))
        XCTAssertNil(check(["nonce": "old"]))
        XCTAssertNil(check(["exp": Double(999_000)]))
        XCTAssertNil(check(["sub": ""]))
    }
}
