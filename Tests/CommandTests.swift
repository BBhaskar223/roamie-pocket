// The things people really say, including every command from the first try on a real iPhone.
import XCTest
@testable import RoamiePocket

final class CommandTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return c
    }
    private func date(_ text: String) -> Date { When.parse(text, calendar: calendar)! }
    private var now: Date { date("2026-12-25 14:00") }
    private func read(_ text: String) -> Command? { Command.read(Heard.fix(text), now: now, calendar: calendar) }
    private func app(_ name: String) -> Command { .open(AppBook.all.first { $0.name == name }!) }

    func testWhatWentWrongOnThePhone() {
        XCTAssertEqual(read("Add some biscuits to my Septo app Septo"), .shop("zepto", item: "biscuits"))
        XCTAssertEqual(read("Open Septo"), app("Zepto"))
        XCTAssertEqual(read("Open up, WhatsApp"), app("WhatsApp"))
        XCTAssertEqual(read("Open up WhatsApp and send a message to Satvik"), .message(to: "Satvik", text: "", sms: false))
        XCTAssertEqual(read("No, it's fine. Just send a message to my dad saying hi."), .message(to: "my dad", text: "hi", sms: false))
        XCTAssertEqual(read("Send a message to my dad saying hi in WhatsApp"), .message(to: "my dad", text: "hi", sms: false))
        for text in ["You didn't send anything", "Didn't make a new reminder", "Did you see?", "There's no one named Zepto"] { XCTAssertNil(read(text), text) }
        XCTAssertFalse(Route.wantsReminder("No, it's fine. Just send a message to my dad saying hi."))
        XCTAssertFalse(Route.wantsReminder("You didn't send anything"))
        XCTAssertFalse(Route.wantsReminder("Didn't make a new reminder"))
    }

    func testOpening() {
        XCTAssertEqual(read("Can you open the YouTube app please"), app("YouTube"))
        XCTAssertEqual(read("launch blink it"), app("Blinkit"))
        XCTAssertEqual(read("open my settings"), app("Settings"))
        XCTAssertEqual(read("open whatsap"), app("WhatsApp"))
        XCTAssertEqual(read("open Foobar"), .unknownApp("Foobar"))
        XCTAssertNil(read("open my basket"))
        XCTAssertNil(read("start explaining photosynthesis"))
        XCTAssertNil(read("What is WhatsApp?"))
        XCTAssertEqual(Set(AppBook.all.map(\.name)).count, AppBook.all.count)
        for app in AppBook.all { for link in app.links { XCTAssertNotNil(URL(string: link), link) } }
    }

    func testMessages() {
        XCTAssertEqual(read("text mum saying I'll be late"), .message(to: "mum", text: "I'll be late", sms: true))
        XCTAssertEqual(read("send my dad a message saying call me"), .message(to: "my dad", text: "call me", sms: false))
        XCTAssertEqual(read("send a message saying happy birthday to Sam"), .message(to: "Sam", text: "happy birthday", sms: false))
        XCTAssertEqual(read("send a text to Sam that I'm outside"), .message(to: "Sam", text: "I'm outside", sms: true))
        XCTAssertEqual(read("say hi to Satvik"), .message(to: "Satvik", text: "hi", sms: false))
        XCTAssertEqual(read("tell Sam Smith I'm late"), .tell("Sam Smith I'm late", sms: false))
        for text in ["tell me a joke", "tell him I'm late", "message from Sam?", "send 500 to Satvik", "send the file to Sam"] { XCTAssertNil(read(text), text) }
        let known = Command.split("Sam Smith I'm late") { $0 == "Sam Smith" }
        XCTAssertEqual(known.name, "Sam Smith")
        XCTAssertEqual(known.text, "I'm late")
        XCTAssertEqual(Command.split("my dad that I'm late") { _ in false }.text, "I'm late")
    }

    func testCallsShopsAndPlaces() {
        XCTAssertEqual(read("Call my mum"), .call("my mum"))
        XCTAssertEqual(read("give Sam a call"), .call("Sam"))
        XCTAssertNil(read("call me an uber"))
        XCTAssertEqual(read("search Amazon for a phone case"), .shop("amazon", item: "phone case"))
        XCTAssertEqual(read("order milk and eggs from Blinkit"), .shop("blinkit", item: "milk and eggs"))
        XCTAssertEqual(read("open Zepto and add biscuits to my cart"), .shop("zepto", item: "biscuits"))
        XCTAssertEqual(read("add bread to my Swiggy Instamart basket"), .shop("instamart", item: "bread"))
        XCTAssertEqual(read("take me to MG Road"), .directions("MG Road"))
        XCTAssertEqual(read("turn on low power mode"), .setting("low power mode", "on"))
        XCTAssertEqual(read("set brightness to 40%"), .setting("brightness", "40"))
        XCTAssertNil(read("turn off my VPN"))
        XCTAssertEqual(read("never mind"), .cancel)
        for shop in Elsewhere.shops { XCTAssertNotNil(Elsewhere.shop(shop, item: "milk"), shop) }
    }

    func testReminders() {
        XCTAssertEqual(read("Remind me to stretch in 2 minutes"), .remind("stretch", due: now.addingTimeInterval(120)))
        XCTAssertEqual(read("remind me to stretch in two minutes"), .remind("stretch", due: now.addingTimeInterval(120)))
        XCTAssertEqual(read("Set a reminder to call mum at 5"), .remind("call mum", due: date("2026-12-25 17:00")))
        XCTAssertEqual(read("remind me tomorrow at 9 to pay rent"), .remind("pay rent", due: date("2026-12-26 09:00")))
        XCTAssertEqual(read("remind me to meet Sam at the gym at 6:30 pm"), .remind("meet Sam at the gym", due: date("2026-12-25 18:30")))
        XCTAssertEqual(read("remind me to buy milk"), .remind("buy milk", due: nil))
        XCTAssertNil(read("remind me to drink water every day at 9"))
        XCTAssertTrue(Route.wantsReminder("remind me to drink water every day at 9"))
        XCTAssertTrue(Route.wantsReminder("No, remind me at 5"))
        XCTAssertTrue(Route.wantsReminder("yes", after: "Shall I remind you?"))
    }

    func testTimes() {
        func at(_ text: String) -> Date? { Timing.parse(text, now: now, calendar: calendar) }
        XCTAssertEqual(at("in an hour"), now.addingTimeInterval(3600))
        XCTAssertEqual(at("in half an hour"), now.addingTimeInterval(1800))
        XCTAssertEqual(at("at 1"), date("2026-12-26 13:00"))
        XCTAssertEqual(at("at 3"), date("2026-12-25 15:00"))
        XCTAssertEqual(at("tomorrow at 5"), date("2026-12-26 17:00"))
        XCTAssertEqual(at("tonight at 9"), date("2026-12-25 21:00"))
        XCTAssertEqual(at("tomorrow morning"), date("2026-12-26 09:00"))
        XCTAssertNil(at("today at 1 pm"))
        XCTAssertNil(at("at the gym"))
        XCTAssertNil(at("banana"))
    }

    func testAFriendsDadIsNotMyDad() {
        let friend = Person(name: "Hasith Dad", numbers: ["+91 90000 00001"])
        let mine = Person(name: "Papa", numbers: ["+91 90000 00002"])
        XCTAssertEqual(People.pick("my dad", from: [friend]), .choose([friend]))
        XCTAssertEqual(People.pick("my dad", from: [friend, mine]), .one(mine))
        XCTAssertEqual(People.pick("dad", from: []), .nobody)
        XCTAssertNil(People.choice("dad", from: [friend]))
        XCTAssertNil(People.choice("no", from: [Person(name: "Nora", numbers: ["12345678"])]))
        XCTAssertTrue(People.searches("my dad").contains("papa"))
    }

    func testChoosingBetweenPeople() {
        let two = Person(name: "Satvik", numbers: ["+91 90000 04732", "+91 90000 02807"])
        guard case .choose(let choices) = People.pick("Satvik", from: [two]) else { return XCTFail("Two numbers need a question") }
        XCTAssertEqual(choices.map(\.ending), ["ending 4732", "ending 2807"])
        XCTAssertEqual(People.choice("the second one", from: choices), choices[1])
        XCTAssertEqual(People.choice("4732", from: choices), choices[0])
        XCTAssertNil(People.choice("Satvik", from: choices))
        XCTAssertNil(People.choice("yes", from: choices))
        XCTAssertEqual(People.choice("yes", from: [choices[0]]), choices[0])
        XCTAssertEqual(People.pick("Satvik", from: [Person(name: "Satvik Rao", numbers: ["12345678"])]), .one(Person(name: "Satvik Rao", numbers: ["12345678"])))
        // The same number saved twice is one person.
        XCTAssertEqual(People.pick("Sam", from: [Person(name: "Sam", numbers: ["+91 98765 43210", "098765 43210"])]), .one(Person(name: "Sam", numbers: ["+91 98765 43210"])))
    }

    func testAnswersMayNotClaimWhatDidNotHappen() {
        for text in ["A reminder was made: send a message to your dad saying hi.", "Done! A message was drafted.", "I've sent it.", "Opening WhatsApp."] { XCTAssertTrue(Honest.claims(text), text) }
        for text in ["Paris is the capital of France.", "I can't open that."] { XCTAssertFalse(Honest.claims(text), text) }
        for text in ["Hmm—no Septo chatter in the inbox. I'll check your notes next.", "Got it—send a message to your dad saying hi.", "Alright—got it. First, I'll see if there's anything in WhatsApp."] { XCTAssertTrue(Honest.promises(text), text) }
        XCTAssertFalse(Honest.promises("You have two events today."))
        XCTAssertFalse(Honest.claims(Honest.cannot))
        XCTAssertFalse(Honest.promises(Honest.cannot))
        XCTAssertTrue(Honest.isQuestion("when is my reminder"))
    }

    func testHearing() {
        XCTAssertEqual(Heard.fix("open septo"), "open Zepto")
        XCTAssertEqual(Heard.closest("Satwik", in: ["Satvik", "Hasith"]), "Satvik")
        XCTAssertNil(Heard.closest("Sam", in: ["Pam"]))
        XCTAssertTrue(Heard.startedAgain("No, it's fine", "Just"))
        XCTAssertFalse(Heard.startedAgain("Open up WhatsApp and", "Open up"))
        XCTAssertFalse(Heard.startedAgain("Send a", "Send a message"))
    }

    func testTheBestVoiceComesFirst() {
        let all = [VoiceChoice(id: "a", name: "Rishi", language: "en-IN", quality: 1), VoiceChoice(id: "b", name: "Ava", language: "en-US", quality: 3),
                   VoiceChoice(id: "c", name: "Zed", language: "en-IN", quality: 2), VoiceChoice(id: "d", name: "Marie", language: "fr-FR", quality: 3)]
        XCTAssertEqual(VoiceChoice.sorted(all, for: "en-IN").map(\.id), ["b", "c", "a"])
    }

    func testNumbersWithoutACountryCode() {
        XCTAssertEqual(Draft.dialCode(region: "IN"), "91")
        XCTAssertEqual(Draft.whatsApp(number: "98765 43210", text: "hi", countryCode: "91")?.absoluteString, "https://wa.me/919876543210?text=hi")
    }

    func testNewSettingsLoadFromAnOlderFile() throws {
        let settings = try JSONDecoder().decode(Settings.self, from: Data(#"{"name":"Sam"}"#.utf8))
        XCTAssertNil(settings.voice)
        XCTAssertTrue(settings.stayInIsland)
        XCTAssertTrue(settings.whosWho.isEmpty)
        var changed = settings
        changed.voice = "x"
        changed.whosWho["dad"] = Person(name: "Papa", numbers: ["1"])
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(changed)), changed)
    }
}
