// The plain rules behind everyday jobs. Nothing here talks to a shop, and no test ever places an order.
import XCTest
@testable import RoamiePocket

final class EverydayTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: Busy replies

    func testOnlyRealMissedCallsCount() {
        for text in ["Missed voice call", "2 missed calls", "Missed video call", "📞 Missed WhatsApp voice call"] { XCTAssertTrue(Busy.isMissedCall(text), text) }
        for text in ["Sorry I missed your call", "Missed you", "Voice message", "missed call from the bank, press 1", ""] { XCTAssertFalse(Busy.isMissedCall(text), text) }
        XCTAssertEqual(Busy.caller(title: "Sam", message: "Missed voice call"), "Sam")
        XCTAssertEqual(Busy.caller(title: "Missed voice call", message: "Sam"), "Sam")
        XCTAssertNil(Busy.caller(title: "Sam", message: "Hello"))
    }

    func testBusyReplyNeedsTheSwitchTheListAndAnHour() {
        var mode = BusyMode(until: now.addingTimeInterval(600), people: ["Sam"])
        func whom(_ name: String) -> String? { Busy.whom(mode, title: name, message: "Missed voice call", now: now) }
        XCTAssertEqual(whom("sam"), "Sam")
        XCTAssertNil(whom("Samantha"))
        mode.log = [BusyReply(name: "Sam", at: now.addingTimeInterval(-600), replied: true)]
        XCTAssertNil(whom("Sam"))
        mode.log = [BusyReply(name: "Sam", at: now.addingTimeInterval(-4000), replied: true)]
        XCTAssertEqual(whom("Sam"), "Sam")
        mode.until = now.addingTimeInterval(-1)
        XCTAssertNil(whom("Sam"))
        XCTAssertEqual(Busy.end(now.addingTimeInterval(90_000), now: now), now.addingTimeInterval(Busy.longest))
    }

    // MARK: Orders

    private func basket(total: Int? = 22_300, warning: String? = nil, payments: [String] = ["Cash"], available: Bool = true) -> Basket {
        Basket(items: [BasketItem(id: "a", skuID: "b", name: "Milk", size: "1 l", quantity: 1, price: 6_000, available: available)],
               total: total, addressID: "home", payments: payments, warning: warning, readAt: now)
    }

    private func problem(_ basket: Basket, seen: String? = nil, orders: [OrderRecord] = [], perOrder: Int = 100_000, perDay: Int = 200_000) -> String? {
        Ordering.problem(basket: basket, seen: seen ?? basket.fingerprint, orders: orders, perOrder: perOrder, perDay: perDay, now: now)
    }

    func testAnOrderNeedsTheExactBasketThatWasShown() {
        XCTAssertNil(problem(basket()))
        XCTAssertNotNil(problem(basket(), seen: basket(total: 22_400).fingerprint))
        XCTAssertNotNil(Ordering.problem(basket: basket(), seen: nil, orders: [], perOrder: 100_000, perDay: 200_000, now: now))
        XCTAssertNotNil(problem(basket(total: nil)))
        XCTAssertNotNil(problem(basket(payments: ["UPI"])))
        XCTAssertNotNil(problem(basket(available: false)))
        XCTAssertNotNil(problem(basket(warning: "Closed")))
    }

    func testSpendingLimitsAndDoubt() {
        XCTAssertNotNil(problem(basket(), perOrder: 22_299))
        let placed = OrderRecord(shop: "x", total: 190_000, items: [], sentAt: now, state: .placed)
        XCTAssertNotNil(problem(basket(), orders: [placed]))
        for state in [OrderRecord.State.sending, .unsure] {
            XCTAssertNotNil(problem(basket(), orders: [OrderRecord(shop: "x", total: 1, items: [], sentAt: now, state: state)]))
        }
        XCTAssertNil(problem(basket(), orders: [OrderRecord(shop: "x", total: 190_000, items: [], sentAt: now, state: .failed)]))
    }

    func testALostReplyIsNeverTakenAsNo() {
        XCTAssertEqual(Ordering.verdict(found: [], sentAt: now, answered: false, now: now.addingTimeInterval(20)), .unsure)
        XCTAssertEqual(Ordering.verdict(found: [], sentAt: now, answered: false, now: now.addingTimeInterval(90)), .notPlaced)
        XCTAssertEqual(Ordering.verdict(found: [], sentAt: now, answered: true, now: now), .notPlaced)
        XCTAssertEqual(Ordering.verdict(found: [("1", now.addingTimeInterval(5))], sentAt: now, answered: false, now: now), .placed("1"))
        XCTAssertEqual(Ordering.verdict(found: [("0", now.addingTimeInterval(-9000))], sentAt: now, answered: true, now: now), .notPlaced)
        XCTAssertEqual(Ordering.verdict(found: [("1", nil)], sentAt: now, answered: true, now: now), .unsure)
    }

    func testMoney() {
        XCTAssertEqual(Money.paise("₹1,223.50"), 122_350)
        XCTAssertNil(Money.paise("free"))
        XCTAssertEqual(Money.show(22_300), "₹223")
        XCTAssertEqual(Money.show(122_350), "₹1223.50")
    }

    func testShoppingList() {
        func read(_ text: String) -> [String] { Ordering.wanted(text).map { "\($0.count) \($0.name)" } }
        XCTAssertEqual(read("2 milk, a dozen eggs and bread"), ["2 milk", "1 dozen eggs", "1 bread"])
        XCTAssertEqual(read("12 eggs"), ["1 12 eggs"])
        XCTAssertEqual(read("500 ml milk; 2 l water"), ["1 500 ml milk", "1 2 l water"])
    }

    func testUsualsNeedThreeSteadyOrders() {
        func order(_ daysAgo: Double) -> OrderRecord { OrderRecord(shop: "x", total: 1, items: ["Milk"], sentAt: now.addingTimeInterval(-daysAgo * 86400), state: .placed) }
        XCTAssertEqual(Ordering.due([order(9), order(6), order(3)], now: now)?.name, "Milk")
        XCTAssertNil(Ordering.due([order(6), order(3)], now: now))
        XCTAssertNil(Ordering.due([order(7), order(4), order(1)], now: now))
    }

    // MARK: Reading the shop's answers

    func testInstamartBasket() throws {
        let raw = #"{"items":[{"spinId":"s","skuId":"k","itemName":"Milk","itemVariant":"1 l","quantity":2,"discountedFinalPrice":60.5,"isInStockAndAvailable":true}],"billBreakdown":{"lineItems":[{"label":"Delivery","value":"₹20"}],"toPay":{"value":"₹141"}},"selectedAddressDetails":{"id":"h","annotation":"Home","address":"1 Road"},"availablePaymentMethods":["Cash"]}"#
        let made = ShopReply.basket(try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]))
        XCTAssertEqual(made.items.first?.price, 6_050)
        XCTAssertEqual(made.total, 14_100)
        XCTAssertEqual(made.addressID, "h")
        XCTAssertTrue(made.takesCash)
        XCTAssertNil(ShopReply.basket([:]).total)
    }

    func testShopRefusalsAndReplies() throws {
        XCTAssertThrowsError(try ShopReply.data(["isError": true, "content": [["type": "text", "text": "No"]]]))
        let stream = Data("event: message\r\ndata: {\"id\":3,\"result\":{}}\r\n\r\n".utf8)
        XCTAssertNotNil(ShopReply.message(stream, id: 3))
        XCTAssertNil(ShopReply.message(stream, id: 4))
        XCTAssertEqual(ShopReply.placed(["orderId": "9", "status": "CONFIRMED"]), "9")
        XCTAssertNil(ShopReply.placed(["orderId": "9", "status": "PENDING_PAYMENT"]))
        XCTAssertNil(ShopReply.placed([:]))
    }

    // MARK: Phone settings and other apps

    func testOnlyListedSettings() {
        XCTAssertEqual(PhoneControl.command("wifi", "off"), "Wi-Fi off")
        XCTAssertEqual(PhoneControl.command("Brightness", "40%"), "Brightness 40")
        XCTAssertNil(PhoneControl.command("Brightness", "140"))
        for name in ["Passcode", "Face ID", "VPN", "Screen Time"] { XCTAssertNil(PhoneControl.command(name, "off")) }
        XCTAssertEqual(PhoneControl.link("Brightness 40")?.absoluteString, "shortcuts://run-shortcut?name=Roamie%20Control&input=text&text=Brightness%2040")
        XCTAssertEqual(Elsewhere.shop("Blinkit", item: "milk & bread")?.absoluteString, "https://blinkit.com/s/?q=milk%20%26%20bread")
        XCTAssertNil(Elsewhere.shop("other", item: "milk"))
    }

    // MARK: Memory

    func testLessonsComeFromLastingWords() {
        XCTAssertNotNil(Recall.lesson(in: "Bullets next time, not a paragraph"))
        XCTAssertNotNil(Recall.lesson(in: "Always keep answers short"))
        for text in ["Remind me next time I'm out", "Should you always do that?", "Never mind that one", "Order milk"] { XCTAssertNil(Recall.lesson(in: text), text) }
    }

    func testRecallPicksWhatFits() {
        let all = ["Vegetarian, no eggs", "Wants summaries as bullets", "Sister is Meera"]
        XCTAssertEqual(Recall.pick(all, for: "summarise this", limit: 1, text: { $0 }, pinned: { _ in false }), ["Wants summaries as bullets"])
        XCTAssertEqual(Recall.pick(all, for: "hello", limit: 1, text: { $0 }, pinned: { $0.hasPrefix("Veg") }), ["Vegetarian, no eggs"])
        XCTAssertTrue(Recall.alike("Likes short answers", "likes short answers!"))
        XCTAssertFalse(Recall.alike("Sister is Meera", "Brother is Arjun"))
    }

    func testAGuessNeedsFourDays() {
        func opened(_ days: [Int]) -> [Moment] { days.map { Moment(at: now.addingTimeInterval(-Double($0) * 86400), sense: .apps, text: "Opened YouTube") } }
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertNil(Notice.guess(opened([0, 1, 2]), known: [], calendar: utc))
        let guess = Notice.guess(opened([0, 1, 2, 3]), known: [], calendar: utc)
        XCTAssertNotNil(guess)
        XCTAssertNil(Notice.guess(opened([0, 1, 2, 3]), known: [guess ?? ""], calendar: utc))
        XCTAssertTrue(Notice.recent(opened([8]), now: now).isEmpty)
    }

    func testOlderSavedFilesLoadAndBrokenOnesAreNotSwallowed() throws {
        let old = Data(#"{"facts":[{"id":"5B1F0A52-7C1B-4C1E-9B0E-0D3C1C6C1A11","text":"Vegetarian"}]}"#.utf8)
        let state = try JSONDecoder().decode(SavedState.self, from: old)
        XCTAssertEqual(state.facts.first?.text, "Vegetarian")
        XCTAssertTrue(state.docs.isEmpty)
        XCTAssertThrowsError(try JSONDecoder().decode(SavedState.self, from: Data(#"{"facts":5}"#.utf8)))
        XCTAssertNoThrow(try JSONDecoder().decode(SavedState.self, from: JSONEncoder().encode(SavedState())))
    }

    @MainActor
    func testNothingIsNoticedUnlessSwitchedOn() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = Store(file: file)
        store.notice(.apps, "Opened Maps")
        XCTAssertTrue(store.state.moments.isEmpty)
        store.state.settings.senses = [.apps]
        store.notice(.apps, "Opened Maps")
        XCTAssertEqual(store.state.moments.count, 1)
        store.state.settings.noticingPaused = true
        store.notice(.apps, "Opened Maps")
        XCTAssertEqual(store.state.moments.count, 1)
    }

    @MainActor
    func testTheDiaryStaysHereAndCapturedTextCannotAct() async {
        XCTAssertEqual(Toolkit.specs.first { $0.name == "get_diary" }?.localOnly, true)
        let refused = await Toolkit.run("get_diary", [:], reader: .claude)
        XCTAssertTrue(refused.hasPrefix("Not allowed"))
        for name in ["fill_basket", "change_setting", "save_fact"] { XCTAssertFalse(Toolkit.withCapturedText.contains(name)) }
        Toolkit.readOthers = true
        defer { Toolkit.readOthers = false }
        for name in ["fill_basket", "change_setting", "save_fact"] {
            let answer = await Toolkit.run(name, [:], reader: nil)
            XCTAssertTrue(answer.hasPrefix("Not allowed"), name)
        }
    }

    // MARK: Pages and files

    func testWishes() {
        XCTAssertEqual(DocWish.read("Make a PDF of https://example.com/a"), DocWish(link: URL(string: "https://example.com/a"), save: .pdf))
        XCTAssertNil(DocWish.read("What does the PDF say?").save)
        XCTAssertTrue(DocWish.read("Make a PDF of that").pointsBack)
        XCTAssertEqual(DocWish.read("Save a summary of this").save, .summary)
    }

    func testOnlyPublicPages() {
        func safe(_ text: String) -> Bool { Web.isSafe(URL(string: text)!) }
        XCTAssertTrue(safe("https://example.com/a"))
        for bad in ["http://example.com", "https://localhost/a", "https://192.168.1.1", "https://router.local", "https://me:pw@example.com",
                    "https://example.com:8443", "file:///etc/hosts", "https://[::1]/", "https://2130706433"] { XCTAssertFalse(safe(bad), bad) }
    }

    func testReadingAnArticle() {
        let html = "<html><head><title>A &amp; B</title></head><body><nav>Menu</nav><h1>Hi</h1><p>One</p><ul><li>Two</li></ul><script>bad()</script></body></html>"
        let page = Web.article(html)
        XCTAssertEqual(page.title, "A & B")
        XCTAssertEqual(page.text, "## Hi\n\nOne\n\n- Two")
        XCTAssertEqual(Block.read(page.text), [.heading("Hi"), .text("One"), .bullet("Two")])
    }

    func testPiecesAndNames() {
        let pieces = Pieces.split(String(repeating: "word word\n", count: 100), size: 120)
        XCTAssertTrue(pieces.allSatisfy { $0.count <= 120 })
        XCTAssertEqual(pieces.joined().filter { $0 == "w" }.count, 200)
        XCTAssertEqual(FileName.safe("a/b: c?"), "a b c")
        XCTAssertEqual(FileName.safe("///"), "Untitled")
        XCTAssertEqual(FileName.unused("a.pdf") { ["a.pdf", "a 2.pdf"].contains($0) }, "a 3.pdf")
        XCTAssertEqual(Tidy.plan(["b", "c.jpg", "a.PDF", ".x.pdf"]), [FileMove(from: "a.PDF", to: "PDFs/a.PDF"), FileMove(from: "c.jpg", to: "Pictures/c.jpg")])
    }

    func testSecretsAreHiddenInFiles() {
        XCTAssertFalse(Triage.hidingSecrets("Card 4111 1111 1111 1111 on file").contains("4111"))
        XCTAssertFalse(Triage.hidingSecrets("Your password is hunter2").contains("hunter2"))
        XCTAssertEqual(Triage.hidingSecrets("Error code 404, call 07700 900123"), "Error code 404, call 07700 900123")
    }

    // MARK: Widget

    func testTheWidgetMovesOnByItself() {
        let start = now.addingTimeInterval(3600)
        let glance = Glance(moments: Glance.moments([("Lunch", start, "")], now: now), madeAt: now)
        XCTAssertEqual(glance.now(now)?.title, "Lunch")
        XCTAssertEqual(glance.now(start)?.title, "Nothing coming up")
        XCTAssertNil(glance.now(now.addingTimeInterval(40 * 3600)))
    }
}
