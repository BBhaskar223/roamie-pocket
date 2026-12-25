// Swiggy Instamart and Zepto, through the shops' own official servers (MCP over HTTPS with OAuth and PKCE).
// Swiggy: https://mcp.swiggy.com/builders/llms-full.txt  Zepto: https://github.com/zeptonow/mcp
// Only `Shopper.placeOrder` can buy anything, and only the basket the person was shown.
import AuthenticationServices
import Foundation
import UIKit

enum Shop: String, CaseIterable, Identifiable {
    case instamart, zepto
    var id: String { rawValue }
    var account: String { "shop." + rawValue }
    var label: String { self == .instamart ? "Swiggy Instamart" : "Zepto" }
    var server: URL { URL(string: self == .instamart ? "https://mcp.swiggy.com/im" : "https://mcp.zepto.co.in/mcp")! }
    var auth: String { self == .instamart ? "https://mcp.swiggy.com/auth" : "https://auth.zepto.co.in" }
    /// Roamie can't buy from Zepto yet, so it only asks Zepto for permission to read.
    var scope: String { self == .instamart ? "mcp:tools" : "tools:read" }
    var resource: String { self == .instamart ? "https://mcp.swiggy.com" : "https://mcp.zepto.co.in" }
}

struct ShopLogin: Codable, Equatable {
    var clientID: String
    var clientSecret: String?
    var access: String
    var refresh: String?
    var ends: Date
}

/// The shop answered and said no, as opposed to an answer that never arrived.
struct ShopRefusal: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

// MARK: - Talking to a shop

@MainActor
final class ShopLink: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let instamart = ShopLink(.instamart)
    static let zepto = ShopLink(.zepto)
    static func to(_ shop: Shop) -> ShopLink { shop == .instamart ? instamart : zepto }

    let shop: Shop
    private var login: ShopLogin?
    private var browser: ASWebAuthenticationSession?
    private var session: String?      // Mcp-Session-Id, for servers that use one
    private var started = false
    private var count = 0

    private init(_ shop: Shop) {
        self.shop = shop
        super.init()
        load()
    }

    var isSignedIn: Bool { load(); return login != nil }

    private func load() {
        guard login == nil, let data = Keychain.read(shop.account) else { return }
        login = try? JSONDecoder().decode(ShopLogin.self, from: data)
    }

    private func save(_ new: ShopLogin?) {
        login = new
        started = false
        session = nil
        Keychain.write(new.flatMap { try? JSONEncoder().encode($0) }, shop.account)
    }

    /// The person signs in on the shop's own page. Roamie never sees their phone number or code.
    func signIn() async throws {
        let state = SignIn.random(), verifier = SignIn.random()
        let loopback = try Loopback(state: state, path: "/callback")
        defer { loopback.stop(); browser = nil }
        let back = "http://127.0.0.1:\(try await loopback.start())/callback"

        let (registered, client) = try await post(shop.auth + "/register", json: [
            "client_name": "Roamie Pocket", "redirect_uris": [back], "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"], "token_endpoint_auth_method": "none", "scope": shop.scope,
        ])
        guard (200...201).contains(registered), let id = client["client_id"] as? String else {
            throw ShopRefusal(message: "\(shop.label) didn't accept Roamie as an app (\(reason(client, registered))).")
        }
        let query = SignIn.form([
            ("response_type", "code"), ("client_id", id), ("redirect_uri", back), ("scope", shop.scope), ("state", state),
            ("code_challenge", SignIn.challenge(for: verifier)), ("code_challenge_method", "S256"), ("resource", shop.resource),
        ])
        guard let page = URL(string: shop.auth + "/authorize?" + query) else { throw ShopRefusal(message: "Couldn't open the sign-in page.") }
        let window = ASWebAuthenticationSession(url: page, callback: .customScheme("roamie")) { @Sendable _, _ in loopback.stop() }
        window.presentationContextProvider = self
        browser = window
        guard window.start() else { throw ShopRefusal(message: "Couldn't open the sign-in page.") }
        let values: [String: String]
        do { values = try await loopback.callback() } catch is CancellationError {
            throw ShopRefusal(message: "Sign-in was closed before it finished.")
        }
        window.cancel()
        guard let code = values["code"], !code.isEmpty else {
            throw ShopRefusal(message: "\(shop.label) sign-in failed: \(values["error"] ?? "no answer").")
        }
        var fields = ["grant_type": "authorization_code", "code": code, "code_verifier": verifier, "redirect_uri": back, "client_id": id,
                      "resource": shop.resource]
        let secret = client["client_secret"] as? String
        if let secret { fields["client_secret"] = secret }
        let (status, tokens) = try await token(fields)
        guard status == 200, let access = tokens["access_token"] as? String else {
            throw ShopRefusal(message: "\(shop.label) sign-in failed (\(reason(tokens, status))).")
        }
        save(ShopLogin(clientID: id, clientSecret: secret, access: access, refresh: tokens["refresh_token"] as? String, ends: ends(tokens)))
    }

    /// Forgets the sign-in here, and tells the shop when it offers a way to.
    func signOut() async {
        load()
        let old = login
        save(nil)
        guard let old else { return }
        if shop == .zepto {
            _ = try? await post(shop.auth + "/revoke", form: [("token", old.refresh ?? old.access), ("client_id", old.clientID)])
        } else {
            _ = try? await post(shop.auth + "/logout", json: [:], bearer: old.access)
        }
    }

    private func freshToken(force: Bool = false) async throws -> String {
        load()
        guard let old = login else { throw ShopRefusal(message: "Sign in to \(shop.label) in Settings first.") }
        if !force, old.ends > Date().addingTimeInterval(300) { return old.access }
        guard let refresh = old.refresh else {
            if !force, old.ends > Date() { return old.access }
            save(nil)
            throw ShopRefusal(message: "Your \(shop.label) sign-in has ended. Sign in again in Settings.")
        }
        var fields = ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": old.clientID]
        if let secret = old.clientSecret { fields["client_secret"] = secret }
        let (status, tokens) = try await token(fields)
        guard login == old else { throw ShopRefusal(message: "\(shop.label) was signed out.") }
        guard status == 200, let access = tokens["access_token"] as? String else {
            if [400, 401].contains(status) { save(nil) }
            throw ShopRefusal(message: "Your \(shop.label) sign-in couldn't be renewed. Sign in again in Settings.")
        }
        save(ShopLogin(clientID: old.clientID, clientSecret: old.clientSecret, access: access,
                       refresh: tokens["refresh_token"] as? String ?? refresh, ends: ends(tokens)))
        return access
    }

    private func ends(_ tokens: [String: Any]) -> Date { Date().addingTimeInterval(tokens["expires_in"] as? Double ?? 3600) }

    private func reason(_ json: [String: Any], _ status: Int) -> String {
        json["error_description"] as? String ?? json["error"] as? String ?? "error \(status)"
    }

    /// Swiggy documents JSON for this. The OAuth standard, which Zepto follows, uses a form.
    private func token(_ fields: [String: String]) async throws -> (Int, [String: Any]) {
        if shop == .instamart { return try await post(shop.auth + "/token", json: fields) }
        return try await post(shop.auth + "/token", form: fields.map { ($0.key, $0.value) })
    }

    private func post(_ address: String, json: [String: Any]? = nil, form: [(String, String)] = [], bearer: String? = nil) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: URL(string: address)!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        } else {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(SignIn.form(form).utf8)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
    }

    // MARK: Tools

    func call(_ tool: String, _ arguments: [String: Any] = [:]) async throws -> [String: Any] {
        try await start()
        return try ShopReply.data(try await rpc("tools/call", ["name": tool, "arguments": arguments]))
    }

    /// The shop's own list of what it offers.
    func toolList() async throws -> String {
        try await start()
        let tools = try await rpc("tools/list", [:])["tools"] as? [[String: Any]] ?? []
        let data = try JSONSerialization.data(withJSONObject: tools, options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private func start() async throws {
        guard !started else { return }
        _ = try await rpc("initialize", ["protocolVersion": "2025-06-18", "capabilities": [String: Any](),
                                         "clientInfo": ["name": "Roamie Pocket", "version": "1.0"]])
        _ = try? await send("notifications/initialized", nil, id: nil)
        started = true
    }

    private func rpc(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        count += 1
        let reply = try await send(method, params, id: count)
        if let error = reply["error"] as? [String: Any] {
            throw ShopRefusal(message: "\(shop.label): \(error["message"] as? String ?? "that didn't work")")
        }
        guard let result = reply["result"] as? [String: Any] else { throw BrainError.message("\(shop.label) sent an answer I couldn't read.") }
        return result
    }

    private func send(_ method: String, _ params: [String: Any]?, id: Int?) async throws -> [String: Any] {
        var body: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if let params { body["params"] = params }
        if let id { body["id"] = id }
        var (status, data) = try await exchange(body, method: method, token: try await freshToken())
        if status == 401 { // refused before anything ran, so asking again is safe
            (status, data) = try await exchange(body, method: method, token: try await freshToken(force: true))
        }
        guard (200...299).contains(status) else {
            let text = "\(shop.label) answered with error \(status)."
            if (400...499).contains(status) { throw ShopRefusal(message: text) }
            throw BrainError.message(text)
        }
        return id == nil ? [:] : ShopReply.message(data, id: id ?? 0) ?? [:]
    }

    private func exchange(_ body: [String: Any], method: String, token: String) async throws -> (Int, Data) {
        var request = URLRequest(url: shop.server, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if method != "initialize" { request.setValue("2025-06-18", forHTTPHeaderField: "MCP-Protocol-Version") }
        if let session { request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        if let new = http?.value(forHTTPHeaderField: "Mcp-Session-Id") { session = new }
        return (http?.statusCode ?? 0, data)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? windows.first ?? ASPresentationAnchor()
    }
}

// MARK: - Reading a shop's answers, tested

enum ShopReply {
    /// The reply with this id, whether it came as plain JSON or as an event stream.
    static func message(_ data: Data, id: Int) -> [String: Any]? {
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { return json }
        let events = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
        for event in events {
            let text = event.components(separatedBy: "\n").filter { $0.hasPrefix("data:") }.map { $0.dropFirst(5) }.joined(separator: "\n")
            if let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], json["id"] as? Int == id { return json }
        }
        return nil
    }

    /// The useful part of a tool's result. Throws the shop's own words when it says no.
    static func data(_ result: [String: Any]) throws -> [String: Any] {
        let structured = result["structuredContent"] as? [String: Any] ?? [:]
        let text = (result["content"] as? [[String: Any]] ?? []).first { $0["type"] as? String == "text" }?["text"] as? String ?? ""
        let envelope = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
        let bad: ([String: Any]) -> Bool = { $0["success"] as? Bool == false && $0["error"] != nil }
        if result["isError"] as? Bool == true || bad(structured) || bad(envelope) {
            let error = structured["error"] ?? envelope["error"]
            let words = (error as? [String: Any])?["message"] as? String ?? error as? String ?? text
            throw ShopRefusal(message: words.isEmpty ? "The shop said no without a reason." : String(words.prefix(300)))
        }
        if !structured.isEmpty { return structured }
        if let inner = envelope["data"] as? [String: Any] { return envelope.merging(inner) { $1 } }
        if !envelope.isEmpty { return envelope }
        throw BrainError.message("The shop's answer had nothing I could read.")
    }

    static func number(_ value: Any?) -> Double? { value as? Double ?? (value as? String).flatMap(Double.init) }

    /// Instamart's `get_cart`.
    static func basket(_ data: [String: Any]) -> Basket {
        var basket = Basket()
        basket.items = (data["items"] as? [[String: Any]] ?? []).compactMap { item in
            guard let id = item["spinId"] as? String, let sku = item["skuId"] as? String else { return nil }
            return BasketItem(id: id, skuID: sku, name: item["itemName"] as? String ?? "Item", size: item["itemVariant"] as? String ?? "",
                              quantity: Int(number(item["quantity"]) ?? 1), price: number(item["discountedFinalPrice"]).map { Int(($0 * 100).rounded()) },
                              available: item["isInStockAndAvailable"] as? Bool ?? false, most: number(item["maxQuantity"]).map { Int($0) })
        }
        let bill = data["billBreakdown"] as? [String: Any] ?? [:]
        basket.lines = (bill["lineItems"] as? [[String: Any]] ?? []).compactMap { line in
            guard let label = line["label"] as? String, let value = line["value"] as? String else { return nil }
            return BasketLine(label: label, value: value)
        }
        // The amount to pay, only as the shop states it.
        basket.total = ((bill["toPay"] as? [String: Any])?["value"] as? String).flatMap(Money.paise)
        let place = data["selectedAddressDetails"] as? [String: Any] ?? [:]
        basket.addressID = place["id"] as? String ?? ""
        let name = place["annotation"] as? String ?? place["category"] as? String ?? ""
        let street = place["address"] as? String ?? data["selectedAddress"] as? String ?? ""
        basket.address = [name, street].filter { !$0.isEmpty }.joined(separator: ", ")
        basket.payments = data["availablePaymentMethods"] as? [String] ?? []
        let missing = data["unserviceableItems"] as? [[String: Any]] ?? []
        if let warning = data["addressWarning"] as? String, !warning.isEmpty { basket.warning = warning }
        else if let warning = (data["cartWarning"] as? [String: Any])?["message"] as? String { basket.warning = warning }
        else if !missing.isEmpty { basket.warning = "\(missing.count) item\(missing.count == 1 ? "" : "s") can't be delivered to this address." }
        return basket
    }

    /// The first real match that is in stock. Adverts only count when there is nothing else.
    static func product(_ data: [String: Any]) -> (spin: String, sku: String)? {
        let products = data["products"] as? [[String: Any]] ?? []
        let ordered = products.filter { $0["isPromoted"] as? Bool != true } + products.filter { $0["isPromoted"] as? Bool == true }
        for product in ordered {
            for kind in product["variations"] as? [[String: Any]] ?? [] where kind["isInStockAndAvailable"] as? Bool == true {
                if let spin = kind["spinId"] as? String, let sku = kind["skuId"] as? String { return (spin, sku) }
            }
        }
        return nil
    }

    static func orders(_ data: [String: Any]) -> [(id: String, made: Date?)]? {
        guard let list = data["orders"] as? [[String: Any]] else { return nil }
        return list.compactMap { order in (order["orderId"] as? String).map { (id: $0, made: Ordering.date(order["createdAt"])) } }
    }

    /// An order number in the reply to `checkout`, or nil when it doesn't clearly say the order went through.
    static func placed(_ data: [String: Any]) -> String? {
        if let id = data["orderId"] as? String, !id.isEmpty, data["status"] as? String != "PENDING_PAYMENT" { return id }
        guard data["allSucceeded"] as? Bool == true else { return nil }
        return (data["orders"] as? [[String: Any]])?.compactMap { $0["orderId"] as? String }.first
    }
}

// MARK: - The basket

struct ShopAddress: Identifiable, Equatable {
    var id: String
    var name: String
    var line: String
}

@MainActor
final class Shopper: ObservableObject {
    static let shared = Shopper()
    @Published var addresses: [ShopAddress] = []
    @Published var problem: String?
    @Published var busy = false
    @Published var news: String?
    /// The basket that was on screen in full. Nothing else can be bought, not even from the Dynamic Island.
    private var seen: String?
    private let link = ShopLink.instamart
    private var store: Store { Store.shared }

    // MARK: Filling it

    /// Finds each thing and adds it to what is already in the basket. Never orders.
    func fill(_ text: String) async -> String {
        let wanted = Array(Ordering.wanted(text).prefix(15))
        guard !wanted.isEmpty else { return "Tell me what to add." }
        guard link.isSignedIn else { return "Sign in to Swiggy in Settings > Shops first. I can also open Blinkit, Zepto or Amazon at a search." }
        busy = true
        problem = nil
        defer { busy = false }
        do {
            Work.shared.step("Filling your Instamart basket", "Looking up your address")
            var basket = ShopReply.basket(try await link.call("get_cart"))
            var address = basket.items.isEmpty ? "" : basket.addressID // what is in it already decides where it goes
            if address.isEmpty {
                try await loadAddresses()
                let usual = store.state.basket?.addressID ?? ""
                address = addresses.first { $0.id == usual }?.id ?? addresses.first { $0.name.lowercased() == "home" }?.id ?? addresses.first?.id ?? ""
            }
            guard !address.isEmpty else { return "Swiggy has no saved address for you. Add one in the Swiggy app first." }

            var lines = basket.items.map { (spin: $0.id, sku: $0.skuID, count: $0.quantity) }
            var missing: [String] = []
            for (index, want) in wanted.enumerated() {
                try Task.checkCancellation()
                Work.shared.step("Filling your Instamart basket", "Finding \(want.name)", index + 1, of: wanted.count)
                guard let match = ShopReply.product(try await link.call("search_products", ["addressId": address, "query": want.name])) else {
                    missing.append(want.name)
                    continue
                }
                if let same = lines.firstIndex(where: { $0.spin == match.spin }) { lines[same].count += want.count }
                else { lines.append((spin: match.spin, sku: match.sku, count: want.count)) }
            }
            try Task.checkCancellation()
            basket = try await update(lines, address: address)
            let sorry = missing.isEmpty ? "" : " I couldn't find \(missing.joined(separator: ", "))."
            guard !basket.items.isEmpty else { return "Nothing was added." + sorry }
            Island.shared.show(.needsYou, basket.total.map { "Order for \(Money.show($0))?" } ?? "Your basket is ready", "\(basket.short) from Instamart",
                               short: basket.total.map(Money.show) ?? "Ready", buttons: .review)
            return "Your Instamart basket is ready to check\(basket.total.map { ", \(Money.show($0)) in total" } ?? ""). Nothing is ordered yet." + sorry
        } catch is CancellationError {
            return "Stopped. Check the basket before you order, in case something was added."
        } catch {
            problem = error.localizedDescription
            return "I couldn't fill the basket: \(error.localizedDescription)"
        }
    }

    /// The shop replaces the whole basket with what it is sent, so everything wanted goes each time. Then it is read back.
    private func update(_ lines: [(spin: String, sku: String, count: Int)], address: String) async throws -> Basket {
        if lines.isEmpty {
            _ = try await link.call("clear_cart")
        } else {
            let items: [[String: Any]] = lines.map { ["spinId": $0.spin, "skuId": $0.sku, "quantity": $0.count] }
            _ = try await link.call("update_cart", ["selectedAddressId": address, "items": items])
        }
        return try await read()
    }

    @discardableResult
    private func read() async throws -> Basket {
        let basket = ShopReply.basket(try await link.call("get_cart"))
        store.state.basket = basket.items.isEmpty ? nil : basket
        return basket
    }

    private func loadAddresses() async throws {
        let data = try await link.call("get_addresses")
        let found = (data["addresses"] as? [[String: Any]] ?? []).compactMap { item -> ShopAddress? in
            guard let id = item["id"] as? String else { return nil }
            return ShopAddress(id: id, name: item["addressTag"] as? String ?? item["addressCategory"] as? String ?? "Address",
                               line: item["addressLine"] as? String ?? "")
        }
        let first = (data["resolution"] as? [String: Any])?["defaultAddressId"] as? String
        addresses = found.filter { $0.id == first } + found.filter { $0.id != first }
    }

    // MARK: What the basket screen does

    private func attempt(_ work: @escaping () async throws -> Void) async {
        busy = true
        problem = nil
        do { try await work() } catch { problem = error.localizedDescription }
        busy = false
    }

    func refresh() async {
        guard link.isSignedIn, !busy else { return }
        problem = nil
        await settle()
        let said = problem
        await attempt {
            try await self.read()
            if self.addresses.isEmpty { try await self.loadAddresses() }
        }
        if problem == nil { problem = said }
    }

    func setCount(_ item: BasketItem, _ count: Int) async {
        guard let basket = store.state.basket else { return }
        let lines = basket.items.map { (spin: $0.id, sku: $0.skuID, count: $0.id == item.id ? count : $0.quantity) }.filter { $0.count > 0 }
        await attempt { _ = try await self.update(lines, address: basket.addressID) }
    }

    /// Stock differs by address, so the same things are looked up again for the new one.
    func deliver(to address: ShopAddress) async {
        guard let old = store.state.basket, old.addressID != address.id else { return }
        await attempt {
            var lines: [(spin: String, sku: String, count: Int)] = []
            var missing: [String] = []
            for item in old.items {
                let query = (item.name + " " + item.size).trimmingCharacters(in: .whitespaces)
                if let match = ShopReply.product(try await self.link.call("search_products", ["addressId": address.id, "query": query])) {
                    lines.append((spin: match.spin, sku: match.sku, count: item.quantity))
                } else { missing.append(item.name) }
            }
            guard !lines.isEmpty else { throw ShopRefusal(message: "None of this can be delivered there, so I left the basket alone.") }
            _ = try await self.link.call("clear_cart")
            _ = try await self.update(lines, address: address.id)
            self.news = "Check each item: I looked them up again for \(address.name)." + (missing.isEmpty ? "" : " Not found: \(missing.joined(separator: ", ")).")
        }
    }

    // MARK: Buying it

    /// Called by the basket screen once every item, fee, the address and the total are showing.
    func shown(_ basket: Basket) { seen = basket.fingerprint }

    /// Offered in the island when the person leaves the app with a basket they have looked through.
    func offerInIsland() {
        guard let basket = store.state.basket, let total = basket.total, seen == basket.fingerprint, !busy, !Work.shared.isBusy else { return }
        Island.shared.show(.needsYou, "Order for \(Money.show(total))?", "\(basket.short) from Instamart", short: Money.show(total), buttons: .order)
    }

    /// Buys the basket the person was shown. Reads it again first: if anything changed, it stops and shows the new one.
    func placeOrder() async {
        guard !busy else { return }
        busy = true
        problem = nil
        news = nil
        defer { busy = false }
        guard let seen, seen == store.state.basket?.fingerprint else {
            problem = "Look through the basket first."
            Island.shared.show(.needsYou, "Look through the basket first", "Then you can order", short: "Review", buttons: .review)
            return
        }
        let fresh: Basket
        do { fresh = try await read() } catch {
            problem = "Nothing was ordered: \(error.localizedDescription)"
            Island.shared.finish("Nothing was ordered", "Open Roamie to see why", mood: .needsYou)
            return
        }
        let settings = store.state.settings
        if let stop = Ordering.problem(basket: fresh, seen: seen, orders: store.state.orders, perOrder: settings.orderLimit * 100, perDay: settings.dayLimit * 100) {
            problem = stop
            Island.shared.finish("Nothing was ordered", stop, mood: .needsYou)
            return
        }
        // Written down before it is sent, so even a crash can't lead to a second order.
        let record = OrderRecord(shop: Shop.instamart.label, total: fresh.total ?? 0, items: fresh.items.map(\.name))
        store.state.orders = Array((store.state.orders + [record]).suffix(300))
        Island.shared.show(.thinking, "Placing your order", fresh.short, short: "Ordering", buttons: .none)
        var answered = false
        do {
            let reply = try await link.call("checkout", ["addressId": fresh.addressID, "paymentMethod": fresh.cashName])
            answered = true
            if let id = ShopReply.placed(reply) { return finish(record, id) }
        } catch let refusal as ShopRefusal {
            answered = true
            problem = refusal.message
        } catch {}
        store.setOrder(record.id, .unsure)
        await settle(answered: answered)
    }

    /// Looks in the shop's own order list whenever an order is in doubt. Never sends it again.
    func settle(answered: Bool = false) async {
        guard let open = store.state.orders.last(where: { $0.state == .sending || $0.state == .unsure }) else { return }
        store.setOrder(open.id, .unsure)
        guard let data = try? await link.call("get_orders"), let found = ShopReply.orders(data) else {
            problem = "I can't tell if your last order went through. Check the Swiggy app before you order again."
            Island.shared.finish("Check your order", "I couldn't tell if it went through", mood: .needsYou)
            return
        }
        switch Ordering.verdict(found: found, sentAt: open.sentAt, answered: answered) {
        case .placed(let id): finish(open, id)
        case .notPlaced:
            store.setOrder(open.id, .failed)
            problem = "The order wasn't placed." + (problem.map { " Swiggy said: \($0)" } ?? "")
            Island.shared.finish("Nothing was ordered", "Open Roamie to see why", mood: .needsYou)
        case .unsure:
            problem = "I can't tell yet if your order went through. Check again in a minute."
            Island.shared.finish("Check your order", "I couldn't tell if it went through", mood: .needsYou)
        }
    }

    /// The person looked in the shop's app and knows what happened.
    func decide(_ order: OrderRecord, placed: Bool) {
        store.setOrder(order.id, placed ? .placed : .failed)
        if placed { store.state.basket = nil }
        problem = nil
    }

    private func finish(_ record: OrderRecord, _ id: String?) {
        store.setOrder(record.id, .placed, shopID: id)
        store.state.basket = nil
        seen = nil
        problem = nil
        news = "Ordered. Pay \(Money.show(record.total)) in cash when it comes."
        Island.shared.finish("Order placed", "Pay \(Money.show(record.total)) in cash when it comes")
    }

    /// What the shop says about the latest order right now.
    func track() async {
        await attempt {
            let data = try await self.link.call("get_orders")
            guard let order = (data["orders"] as? [[String: Any]])?.first else { self.news = "Swiggy shows no recent orders."; return }
            let words = [order["statusMessage"] as? String ?? order["currentStatus"] as? String ?? order["status"] as? String,
                         (order["estimatedDeliveryTime"] as? String).map { "Expected: \($0)" }].compactMap { $0 }
            self.news = "Swiggy says: \(words.joined(separator: ". ")). Checked \(Brief.time(Date()))."
        }
    }
}
