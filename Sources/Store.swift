// Everything Roamie keeps lives in one private file on this iPhone. Keys and sign-ins are in the Keychain.
import Foundation
import Security

struct InboxItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var app: String
    var title: String
    var message: String
    var at = Date()
    var urgency: Urgency = .normal
    var needsReply = false
    var handled = false
}

struct Commitment: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var due: Date?
    var repeats: Repeat?
    var seriesStart: Date?
    var doneAt: Date?
    var shortID: String { String(id.uuidString.prefix(4)).lowercased() }
}

/// One thing Roamie knows: about the person, or a lesson about how they like things done.
/// Everything but the text is optional, so older saved files still load.
struct Fact: Codable, Identifiable, Equatable {
    var id = UUID()
    var text: String
    var at: Date?
    var origin: Origin?
    var isLesson: Bool?
    var pinned: Bool?
    var lastUsed: Date?
    var isGuess: Bool { origin == .guess }
    var shortID: String { String(id.uuidString.prefix(4)).lowercased() }
}

struct ChatTurn: Codable, Identifiable, Equatable {
    var id = UUID()
    var mine: Bool
    var text: String
    var at = Date()
    /// Came from, or touched, the inbox or contacts: never sent to the cloud as history unless that is allowed.
    var isPrivate = false
    /// Which AI answered.
    var by: String?
    /// Built from the diary or activity: never sent to any online AI.
    var localOnly: Bool?
    /// A document made for this answer, what was remembered from it, and which memories shaped it.
    var doc: UUID?
    var learned: UUID?
    var used: [UUID]?
    var good: Bool?
}

/// A file Roamie made, with where it came from, so "what did that article say?" works later.
struct Doc: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: DocKind
    var file: String         // the name inside its folder
    var title: String
    var source: String       // a web address, or "From our chat"
    var summary: String
    var pages: Int?
    var at = Date()
}

/// Something Roamie prepared that only happens when the person taps it.
struct Proposal: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case message, call, event, setting, link }
    var id = UUID()
    var kind: Kind
    var title: String
    var detail: String
    var url: URL?
    var start: Date?
    var minutes: Int?
    /// For messages, so the text can be changed before it opens.
    var name: String?
    var number: String?
    var isSMS: Bool?
}

struct Settings: Codable, Equatable {
    var name = ""
    var brain: BrainChoice = .apple
    var autoProvider: Provider = .claude      // who Auto asks when a question needs an online AI
    var models: [String: String] = [:]        // only the ones changed by hand
    var mayReadPrivate: Set<Provider> = []    // who may see messages and contacts
    var speakReplies = true
    var briefHour = 8
    var wrapHour = 20
    var briefOn = true
    var wrapOn = true
    var headsUpMinutes = 15
    var people = ""          // comma separated: always urgent
    var countryCode = ""     // for WhatsApp numbers saved without one
    var lock = false
    var welcomed = false
    var senses: Set<Sense> = []        // what Roamie may notice; all off at first
    var noticingPaused = false
    var learning = true
    var orderLimit = 1000              // rupees, for one order
    var dayLimit = 2000                // rupees, for one day
    var voice: String?                 // nil: the best one on this iPhone
    var stayInIsland = true            // a resting Roamie in the Dynamic Island after leaving the app
    var whosWho: [String: Person] = [:] // "dad" is this contact, once they said so
    /// For numbers saved without a country code.
    var dialCode: String { countryCode.isEmpty ? Draft.dialCode(region: Locale.current.region?.identifier ?? "") : countryCode }
    func notices(_ sense: Sense) -> Bool { senses.contains(sense) && !noticingPaused }
    func model(for provider: Provider) -> String {
        let chosen = (models[provider.rawValue] ?? "").trimmingCharacters(in: .whitespaces)
        return chosen.isEmpty ? provider.defaultModel : chosen
    }
    var importantPeople: [String] {
        people.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
}

extension Settings {
    /// Fills in anything an older saved file doesn't have, so an update never loses what was saved.
    init(from decoder: Decoder) throws {
        self.init()
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func load<T: Decodable>(_ key: CodingKeys, _ into: inout T) {
            if let value = try? box.decode(T.self, forKey: key) { into = value }
        }
        load(.name, &name)
        load(.brain, &brain)
        load(.autoProvider, &autoProvider)
        load(.models, &models)
        load(.mayReadPrivate, &mayReadPrivate)
        load(.speakReplies, &speakReplies)
        load(.briefHour, &briefHour)
        load(.wrapHour, &wrapHour)
        load(.briefOn, &briefOn)
        load(.wrapOn, &wrapOn)
        load(.headsUpMinutes, &headsUpMinutes)
        load(.people, &people)
        load(.countryCode, &countryCode)
        load(.lock, &lock)
        load(.welcomed, &welcomed)
        load(.senses, &senses)
        load(.noticingPaused, &noticingPaused)
        load(.learning, &learning)
        load(.orderLimit, &orderLimit)
        load(.dayLimit, &dayLimit)
        load(.voice, &voice)
        load(.stayInIsland, &stayInIsland)
        load(.whosWho, &whosWho)
    }
}

struct SavedState: Codable {
    var inbox: [InboxItem] = []
    var commitments: [Commitment] = []
    var facts: [Fact] = []
    var chat: [ChatTurn] = []
    var proposals: [Proposal] = []
    var settings = Settings()
    var docs: [Doc] = []
    var moments: [Moment] = []
    var diary: [DiaryDay] = []
    var busy = BusyMode()
    var basket: Basket?
    var orders: [OrderRecord] = []
    var rejected: [String] = []        // guesses the person said no to
    var folder: Data?                  // permission to one folder they picked
    var lastTidy: [FileMove] = []
}

extension SavedState {
    /// A part that isn't in an older file starts empty. A part that is there but broken throws, so the file is kept aside.
    init(from decoder: Decoder) throws {
        self.init()
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func load<T: Decodable>(_ key: CodingKeys, _ into: inout T) throws {
            if let value = try box.decodeIfPresent(T.self, forKey: key) { into = value }
        }
        try load(.inbox, &inbox)
        try load(.commitments, &commitments)
        try load(.facts, &facts)
        try load(.chat, &chat)
        try load(.proposals, &proposals)
        try load(.settings, &settings)
        try load(.docs, &docs)
        try load(.moments, &moments)
        try load(.diary, &diary)
        try load(.busy, &busy)
        try load(.orders, &orders)
        try load(.rejected, &rejected)
        try load(.lastTidy, &lastTidy)
        basket = try box.decodeIfPresent(Basket.self, forKey: .basket)
        folder = try box.decodeIfPresent(Data.self, forKey: .folder)
    }
}

@MainActor
final class Store: ObservableObject {
    static let shared = Store()
    @Published var state = SavedState() { didSet { save() } }
    /// Set when the file exists but can't be read yet (iPhone restarted and not unlocked), so it is never overwritten.
    private(set) var readOnly = false
    private var loading = true
    private let file: URL

    init(file: URL? = nil) {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.file = file ?? folder.appendingPathComponent("roamie.json")
        reload()
    }

    func reload() {
        loading = true
        defer { loading = false }
        guard FileManager.default.fileExists(atPath: file.path) else { readOnly = false; return }
        guard let data = try? Data(contentsOf: file) else { readOnly = true; return }
        readOnly = false
        if let saved = try? JSONDecoder().decode(SavedState.self, from: data) {
            state = saved
        } else {
            // Unreadable: kept aside instead of being overwritten.
            let aside = file.deletingPathExtension().appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: file, to: aside)
        }
    }

    private func save() {
        guard !loading, !readOnly, let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    // MARK: Inbox

    var waiting: [InboxItem] { state.inbox.filter { $0.needsReply && !$0.handled } }

    /// nil when it was not kept: empty, a one-time code, or the same notification again.
    func addToInbox(app: String, title: String, message: String) -> InboxItem? {
        if readOnly { reload() }
        let body = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !readOnly, !(title.isEmpty && body.isEmpty), !Triage.isSecret("\(title) \(body)") else { return nil }
        let repeated = state.inbox.contains {
            $0.app == app && $0.title == title && $0.message == body && Date().timeIntervalSince($0.at) < 60
        }
        guard !repeated else { return nil }
        let verdict = Triage.judge(app: app, title: title, message: body, people: state.settings.importantPeople)
        let item = InboxItem(app: app, title: title, message: String(body.prefix(4000)),
                             urgency: verdict.urgency, needsReply: verdict.needsReply)
        let oldest = Date().addingTimeInterval(-14 * 86400)
        state.inbox = Array(([item] + state.inbox).filter { $0.at > oldest }.prefix(500))
        return item
    }

    func setHandled(_ id: UUID, _ handled: Bool = true) {
        guard let index = state.inbox.firstIndex(where: { $0.id == id }) else { return }
        state.inbox[index].handled = handled
    }

    // MARK: Commitments

    var openCommitments: [Commitment] {
        state.commitments.filter { $0.doneAt == nil }
            .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
    }

    @discardableResult
    func addCommitment(_ text: String, due: Date?, repeats: Repeat? = nil) -> Commitment {
        // A retried request must not save the same thing twice.
        if let same = openCommitments.first(where: {
            $0.text.caseInsensitiveCompare(text) == .orderedSame && $0.repeats == repeats
                && abs(($0.due ?? .distantPast).timeIntervalSince(due ?? .distantPast)) < 90
        }) { return same }
        let item = Commitment(text: text, due: due, repeats: due == nil ? nil : repeats, seriesStart: due)
        state.commitments.append(item)
        return item
    }

    func complete(_ id: UUID) {
        guard let index = state.commitments.firstIndex(where: { $0.id == id }) else { return }
        let item = state.commitments[index]
        if let rule = item.repeats, let due = item.due {
            state.commitments[index].due = rule.next(from: item.seriesStart ?? due, after: max(Date(), due))
        } else {
            state.commitments[index].doneAt = Date()
        }
    }

    func drop(_ id: UUID) { state.commitments.removeAll { $0.id == id } }

    /// Moves this one time only: a repeating series keeps its usual time afterwards.
    func move(_ id: UUID, to due: Date) {
        guard let index = state.commitments.firstIndex(where: { $0.id == id }) else { return }
        state.commitments[index].due = due
    }

    func commitment(short: String) -> Commitment? {
        let key = short.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return openCommitments.first { $0.shortID == key }
    }

    // MARK: Chat and proposals

    @discardableResult
    func addTurn(mine: Bool, _ text: String, isPrivate: Bool, by: String? = nil) -> UUID {
        let turn = ChatTurn(mine: mine, text: text, isPrivate: isPrivate, by: by)
        state.chat = Array((state.chat + [turn]).suffix(200))
        return turn.id
    }

    func change(_ turn: UUID, _ edit: (inout ChatTurn) -> Void) {
        guard let index = state.chat.firstIndex(where: { $0.id == turn }) else { return }
        edit(&state.chat[index])
    }

    // MARK: Memory

    /// Only ever called with the person's own words or a tap. A newer entry replaces an older one about the same thing.
    @discardableResult
    func remember(_ text: String, origin: Origin, isLesson: Bool = false) -> Fact? {
        let clean = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
        guard clean.count > 2, !Triage.isSecret(clean) else { return nil }
        let new = Fact(text: clean, at: Date(), origin: origin, isLesson: isLesson)
        state.facts.removeAll { ($0.isLesson ?? false) == isLesson && Recall.alike($0.text, clean) }
        state.facts.append(new)
        return new
    }

    func forget(_ id: UUID) {
        if let guess = state.facts.first(where: { $0.id == id && $0.isGuess }) { state.rejected.append(guess.text) }
        state.facts.removeAll { $0.id == id }
        for index in state.chat.indices where state.chat[index].learned == id { state.chat[index].learned = nil }
    }

    /// The entries to show an AI for this question. Guesses stay out until the person says they're right.
    func recall(_ question: String, limit: Int) -> [Fact] {
        let known = state.facts.filter { !$0.isGuess }
        let lessons = Recall.pick(known.filter { $0.isLesson == true }, for: question, limit: limit / 2, text: \.text, pinned: { $0.pinned == true })
        let facts = Recall.pick(known.filter { $0.isLesson != true }, for: question, limit: limit - lessons.count, text: \.text, pinned: { $0.pinned == true })
        return lessons + facts
    }

    // MARK: Noticing

    /// Does nothing unless the person switched this one on.
    func notice(_ sense: Sense, _ text: String) {
        guard !readOnly, state.settings.notices(sense), !text.isEmpty, !Triage.isSecret(text) else { return }
        state.moments = Notice.recent(state.moments + [Moment(sense: sense, text: String(text.prefix(120)))])
    }

    /// Clears old activity, writes yesterday's diary and offers at most one guess.
    func lookBack(now: Date = Date()) {
        guard !readOnly else { return }
        let calendar = Calendar.current
        let kept = Notice.recent(state.moments, now: now)
        if kept.count != state.moments.count { state.moments = kept }
        guard let day = calendar.date(byAdding: .day, value: -1, to: now), !state.settings.senses.isEmpty else { return }
        let key = Notice.key(day)
        if !state.diary.contains(where: { $0.id == key }) {
            let text = Notice.diary(moments: kept.filter { calendar.isDate($0.at, inSameDayAs: day) },
                                    done: state.commitments.filter { $0.doneAt.map { calendar.isDate($0, inSameDayAs: day) } ?? false }.map(\.text),
                                    documents: state.docs.filter { calendar.isDate($0.at, inSameDayAs: day) }.map(\.title))
            if !text.isEmpty { state.diary = Array(([DiaryDay(id: key, text: text)] + state.diary).prefix(400)) }
        }
        if state.settings.learning, !state.facts.contains(where: \.isGuess),
           let guess = Notice.guess(kept, known: state.facts.map(\.text) + state.rejected) {
            state.facts.append(Fact(text: guess, at: now, origin: .guess))
        }
    }

    // MARK: Orders

    func setOrder(_ id: UUID, _ state: OrderRecord.State, shopID: String? = nil) {
        guard let index = self.state.orders.firstIndex(where: { $0.id == id }) else { return }
        self.state.orders[index].state = state
        if let shopID { self.state.orders[index].shopID = shopID }
    }

    func propose(_ proposal: Proposal) {
        state.proposals.removeAll { $0.kind == proposal.kind && $0.title == proposal.title && $0.start == proposal.start }
        state.proposals = Array(([proposal] + state.proposals).prefix(8))
    }

    func eraseEverything() {
        state = SavedState()
        for provider in Provider.allCases { Keychain.setKey(nil, for: provider) }
        for shop in Shop.allCases { Keychain.write(nil, shop.account) }
    }
}

/// Keys and sign-ins. They never leave this iPhone in a backup and are never written to the saved file.
enum Keychain {
    static func key(for provider: Provider) -> String? {
        read("key." + provider.rawValue).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func setKey(_ key: String?, for provider: Provider) {
        let clean = (key ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        write(clean.isEmpty ? nil : Data(clean.utf8), "key." + provider.rawValue)
    }

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "roamie.cloud", kSecAttrAccount as String: account]
    }

    static func read(_ account: String) -> Data? {
        var ask = query(account)
        ask[kSecReturnData as String] = true
        var out: CFTypeRef?
        return SecItemCopyMatching(ask as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func write(_ data: Data?, _ account: String) {
        guard let data else { SecItemDelete(query(account) as CFDictionary); return }
        // Replaced in place, so a failed write can't lose the old value.
        guard SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound else { return }
        var add = query(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}
