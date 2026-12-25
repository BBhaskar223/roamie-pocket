// Carries out the clear commands that Commands.swift understands, and asks back when something is missing.
// Opening an app needs no tap. Sending, calling and buying still finish with the person's own tap in that app.
import Foundation
import UIKit

@MainActor
final class Doer: ObservableObject {
    static let shared = Doer()

    enum Job { case message(String, sms: Bool), call }
    enum Need { case person(Job), words(Person, sms: Bool), time(String) }
    struct Question {
        var need: Need
        var who = ""
        var choices: [Person] = []
    }
    /// Something Roamie asked and still needs. The next thing said is read as the answer.
    @Published private(set) var question: Question?
    /// Opened after the answer has started to be spoken.
    private var next: (() async -> Void)?

    private var store: Store { Store.shared }
    private var isInFront: Bool { UIApplication.shared.applicationState == .active }

    /// nil when this isn't a clear command, and then an AI answers.
    func hear(_ text: String) async -> String? {
        let command = Command.read(text)
        if let open = question {
            if command == .cancel { question = nil; return say(text, "OK, I've left it.") }
            if command == nil || takesAnything(open, command), let reply = await answer(text, open) { return reply }
            question = nil
        }
        guard let command else { return nil }
        switch command {
        case .cancel: return say(text, "OK.")
        case .open(let app):
            open(app.links, store: app.storeID, name: app.name)
            return say(text, isInFront ? "Opening \(app.name)." : "It's ready: open Roamie and tap Open.")
        case .unknownApp(let name):
            return say(text, "I don't know how to open “\(name)”. iOS only lets me open apps whose link I know.")
        case .message(let to, let words, let sms): return await message(text, to, words, sms)
        case .tell(let joined, let sms):
            let part = Command.split(joined) { name in PhoneData.shared.names.contains { Heard.plain($0) == Heard.plain(name) } }
            // "Tell stories" has nobody in it: leave that to the AI.
            guard People.isFamily(part.name) || !PhoneData.shared.look(for: part.name).isEmpty else { return nil }
            return await message(text, part.name, part.text, sms)
        case .call(let who):
            let digits = who.filter { $0.isNumber || $0 == "+" }
            if digits.count >= 3, digits.count * 2 > who.count { return start(text, .call, Person(name: who, numbers: [digits])) }
            return find(text, who, .call)
        case .shop(let shop, let item): return await buy(text, shop, item)
        case .directions(let place):
            guard let link = Elsewhere.directions(to: place) else { return nil }
            offer("Go to \(place)", "Opens Maps with the route.", link)
            return say(text, isInFront ? "Opening the route to \(place)." : "The route is ready: open Roamie and tap Open.")
        case .setting(let name, let value):
            guard let wish = PhoneControl.command(name, value), let link = PhoneControl.link(wish) else { return nil }
            store.propose(Proposal(kind: .setting, title: wish, detail: "Runs your \(PhoneControl.shortcut) shortcut.", url: link))
            return say(text, "Tap the card to set \(wish). It uses your \(PhoneControl.shortcut) shortcut, because iOS won't let me do it alone.")
        case .remind(let what, let due): return await remind(text, what, due)
        }
    }

    /// Called once the reply is showing, and being spoken.
    func carryOn() {
        guard let work = next else { return }
        next = nil
        Task { try? await Task.sleep(for: .seconds(0.9)); await work() }
    }

    func choose(_ person: Person) {
        guard let open = question, case .person(let job) = open.need else { return }
        question = nil
        _ = picked("\(person.name), \(person.ending)", person, job, asked: open.who)
        carryOn()
    }

    func dropQuestion() { question = nil }

    // MARK: Answers to a question

    /// After "What should I say?" almost anything is the message, even if it sounds like a command.
    private func takesAnything(_ open: Question, _ command: Command?) -> Bool {
        guard case .words = open.need else { return false }
        if case .some(.open) = command { return false }
        return true
    }

    private func answer(_ text: String, _ open: Question) async -> String? {
        switch open.need {
        case .person(let job):
            if let person = People.choice(text, from: open.choices) { question = nil; return picked(text, person, job, asked: open.who) }
            // A different name: "it's saved as Nana".
            guard text.split(separator: " ").count <= 8, !text.hasSuffix("?") else { return nil }
            let again = "What name are they saved under? You can also say cancel."
            if People.isNo(text) { question = Question(need: open.need, who: open.who); return say(text, "OK. " + again) }
            let name = text.replacingOccurrences(of: "(?i)^(no,? |it's |its |it is |he's |she's |saved as |under |called |the one called )+", with: "", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " .,!"))
            guard case .one(let person) = People.pick(name, from: PhoneData.shared.look(for: name)) else { return say(text, "I couldn't match that to one contact. " + again) }
            question = nil
            return picked(text, person, job, asked: open.who)
        case .words(let person, let sms):
            question = nil
            let words = text.replacingOccurrences(of: "(?i)^(say|saying|write|tell (him|her|them)) (that )?", with: "", options: .regularExpression)
            return start(text, .message(words, sms: sms), person)
        case .time(let what):
            if let date = Timing.parse(text) { question = nil; return await save(text, what, date) }
            guard text.range(of: "(?i)\\b(no time|any ?time|whenever|no|doesn't matter)\\b", options: .regularExpression) != nil else { return nil }
            question = nil
            return await save(text, what, nil)
        }
    }

    private func picked(_ text: String, _ person: Person, _ job: Job, asked: String) -> String {
        if People.isFamily(asked) { store.state.settings.whosWho[People.key(asked)] = person }
        if case .message(let words, let sms) = job, words.isEmpty { return askWords(text, person, sms) }
        return start(text, job, person)
    }

    // MARK: People

    private func find(_ text: String, _ who: String, _ job: Job) -> String {
        guard PhoneData.shared.contactsAllowed else { return say(text, "I need your contacts for that. Allow them in iOS Settings, Apps, Roamie.") }
        switch PhoneData.shared.who(who) {
        case .one(let person):
            if case .message(let words, let sms) = job, words.isEmpty { return askWords(text, person, sms) }
            return start(text, job, person)
        case .choose(let people):
            question = Question(need: .person(job), who: who, choices: Array(people.prefix(5)))
            if people.count == 1 { return say(text, "I only found \(people[0].name). Is that who you mean by \(who)? If not, tell me the name they're saved under.") }
            return say(text, "Which \(who)? " + people.prefix(5).map { "\($0.name), \($0.ending)" }.joined(separator: "; ") + ".")
        case .nobody:
            question = Question(need: .person(job), who: who)
            return say(text, "I can't find \(who) in your contacts. What name are they saved under?")
        }
    }

    private func askWords(_ text: String, _ person: Person, _ sms: Bool) -> String {
        question = Question(need: .words(person, sms: sms), who: person.name)
        return say(text, "What should I say to \(person.name)?")
    }

    private func message(_ text: String, _ to: String, _ words: String, _ sms: Bool) async -> String { find(text, to, .message(words, sms: sms)) }

    private func start(_ text: String, _ job: Job, _ person: Person) -> String {
        let number = person.numbers.first
        switch job {
        case .call:
            guard let number, let link = Draft.call(number: number) else { return say(text, "\(person.name) has no phone number saved.") }
            offer("Call \(person.name)", number, link, kind: .call)
            return say(text, isInFront ? "Calling \(person.name). Tap Call to confirm." : "The call to \(person.name) is ready: open Roamie and tap Call.")
        case .message(let words, let sms):
            let link = sms ? number.flatMap { Draft.sms(number: $0, text: words) } : Draft.whatsApp(number: number, text: words, countryCode: store.state.settings.dialCode)
            guard let link else { return say(text, "I couldn't make that message.") }
            let app = sms ? "Messages" : "WhatsApp"
            offer("\(app) \(person.name)", words, link, kind: .message, person: person, sms: sms)
            return say(text, isInFront ? "Opening \(app) with “\(words)” for \(person.name). Press Send there."
                : "Your message to \(person.name) is ready: open Roamie and tap Check and send.")
        }
    }

    // MARK: Shops and reminders

    private func buy(_ text: String, _ shop: String, _ item: String) async -> String {
        if shop == "instamart", ShopLink.instamart.isSignedIn {
            store.addTurn(mine: true, text, isPrivate: false)
            let reply = await Work.shared.run("Filling your basket") { await Shopper.shared.fill(item) }
            store.addTurn(mine: false, reply, isPrivate: false)
            if !Island.shared.isWaiting { Island.shared.finish("Done", "Open Roamie to see your basket") }
            return reply
        }
        guard let link = Elsewhere.shop(shop, item: item) else { return say(text, "What should I look for?") }
        let name = AppBook.find(shop)?.name ?? shop.capitalized
        offer("Find \(item) on \(name)", "Opens \(name) at a search. You choose and pay there.", link)
        return say(text, isInFront ? "Opening \(name) at \(item). Tap Add on the one you want." : "It's ready: open Roamie and tap Open.")
    }

    private func remind(_ text: String, _ what: String, _ due: Date?) async -> String {
        guard due == nil else { return await save(text, what, due) }
        question = Question(need: .time(what))
        return say(text, "When should I remind you to \(what)?")
    }

    private func save(_ text: String, _ what: String, _ due: Date?) async -> String {
        guard !store.readOnly else { return say(text, "I couldn't save that. Unlock your iPhone and try again.") }
        store.addCommitment(what, due: due)
        await Planner.rebuild()
        let silent = await Planner.canNotify() ? "" : " Notifications are off for Roamie, so turn them on in iOS Settings or you won't hear it."
        return say(text, (due.map { "Saved. I'll remind you to \(what), \(Toolkit.stamp($0))." } ?? "Saved without a time: \(what).") + silent)
    }

    // MARK: Opening things

    /// Keeps a card until the app has really opened, so nothing is lost if it doesn't.
    private func offer(_ title: String, _ detail: String, _ link: URL, kind: Proposal.Kind = .link, person: Person? = nil, sms: Bool = false) {
        let card = Proposal(kind: kind, title: title, detail: detail, url: link, name: person?.name, number: person?.numbers.first,
                            isSMS: kind == .message ? sms : nil)
        store.propose(card)
        guard isInFront else { return }
        next = { [weak self] in
            if await Self.launch(link) { self?.store.state.proposals.removeAll { $0.id == card.id } }
            else { self?.failed("I couldn't open that app. Is it installed? The card is still here to try again.") }
        }
    }

    private func open(_ links: [String], store storeID: String?, name: String) {
        let ways = links.compactMap(URL.init(string:))
        guard isInFront else {
            if let first = ways.first { store.propose(Proposal(kind: .link, title: "Open \(name)", detail: "You asked for this.", url: first)) }
            return
        }
        next = { [weak self] in
            for way in ways where await Self.launch(way, appOnly: true) { return }
            if let storeID, let page = URL(string: "https://apps.apple.com/app/id\(storeID)"), await Self.launch(page) {
                self?.failed("\(name) didn't open directly, so I opened its App Store page. Tap Open there.")
                return
            }
            self?.failed("I couldn't open \(name). It may not be installed.")
        }
    }

    private static func launch(_ link: URL, appOnly: Bool = false) async -> Bool {
        await UIApplication.shared.open(link, options: appOnly && link.scheme == "https" ? [.universalLinksOnly: true] : [:])
    }

    private func failed(_ text: String) {
        store.addTurn(mine: false, text, isPrivate: false)
        Island.shared.finish("That didn't open", mood: .needsYou)
    }

    /// Names and numbers may be in here, so it stays out of anything sent to an online AI.
    private func say(_ asked: String, _ reply: String) -> String {
        store.addTurn(mine: true, asked, isPrivate: true)
        store.addTurn(mine: false, reply, isPrivate: true)
        if isInFront { Island.shared.finish(question == nil ? String(reply.prefix(while: { $0 != "." })) : "I need one thing", reply, mood: question == nil ? .done : .needsYou) }
        return reply
    }
}
