import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Home

struct HomeView: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var router = Router.shared
    @ObservedObject private var work = Work.shared
    @State private var next: EventLite?
    @State private var reply: Proposal?
    @State private var writing: UUID?
    @State private var problem: String?

    private struct Row: Identifiable {
        var id: String
        var icon: String
        var title: String
        var detail: String
        var button: String
        var strong = false
        var action: () -> Void
    }

    var body: some View {
        NavigationStack(path: $router.path) {
            ScrollView {
                VStack(spacing: 24) {
                    Buddy(mood: mood).frame(width: 200, height: 200).padding(.top, 8)
                    Text(headline).font(.title.bold()).multilineTextAlignment(.center).foregroundStyle(Look.ink).padding(.horizontal, 12)
                    if !rows.isEmpty {
                        VStack(spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                if index > 0 { Divider().overlay(Look.line) }
                                HStack(spacing: 12) {
                                    IconTile(name: row.icon)
                                    Words(row.title, row.detail)
                                    PillButton(row.button, quiet: !row.strong, action: row.action)
                                }
                                .padding(14)
                            }
                        }
                        .card()
                    }
                    ForEach(store.state.proposals.prefix(2)) { ProposalCard(item: $0).card() }
                }
                .padding(20)
            }
            .background(Look.back)
            .safeAreaInset(edge: .bottom) { askBar }
            .navigationTitle(Date().formatted(.dateTime.weekday(.wide).day().month(.wide)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Settings", systemImage: "slider.horizontal.3") { router.path.append(.settings) } }
            .navigationDestination(for: Router.Page.self) { page in
                switch page {
                case .chat: ChatView()
                case .basket: BasketView()
                case .settings: SettingsView()
                case .busy: BusyView()
                case .canDo: CanDoView()
                case .noticing: NoticingView()
                }
            }
            .task(id: store.state.commitments) { load() }
            .refreshable { load(); await Planner.rebuild() }
            .sheet(item: $reply) { DraftView(item: $0) }
            .problemAlert($problem)
        }
    }

    private func load() {
        let now = Date()
        next = PhoneData.shared.agenda(from: now, to: now.addingTimeInterval(24 * 3600)).filter { !$0.allDay && $0.start > now }.min { $0.start < $1.start }
    }

    private var mood: Mood {
        if work.isBusy { return .thinking }
        return store.state.proposals.isEmpty && store.state.basket == nil ? .calm : .needsYou
    }

    private var headline: String {
        if let title = work.title { return title }
        let due = store.openCommitments.first { ($0.due ?? .distantFuture) > Date() }
        if let next, next.start < due?.due ?? .distantFuture { return "\(next.title) is at \(Brief.time(next.start))" }
        if let due, let time = due.due, Calendar.current.isDateInToday(time) { return "\(due.text), at \(Brief.time(time))" }
        return "Nothing needs you right now"
    }

    /// At most three, the most useful first.
    private var rows: [Row] {
        var out: [Row] = []
        if let doubt = store.state.orders.last(where: { $0.state == .unsure || $0.state == .sending }) {
            out.append(Row(id: "doubt", icon: "exclamationmark.triangle", title: "Did this order go through?", detail: "\(doubt.shop), \(Money.show(doubt.total))",
                           button: "Check", strong: true) { router.path.append(.basket) })
        } else if let basket = store.state.basket {
            out.append(Row(id: "basket", icon: "bag", title: "Your basket is ready", detail: basket.total.map(Money.show) ?? basket.short,
                           button: "Review", strong: true) { router.path.append(.basket) })
        }
        if let item = store.waiting.first(where: { !$0.title.isEmpty && $0.app != "Phone" }) {
            out.append(Row(id: "wait", icon: "bubble.left", title: "\(item.title) is waiting for you",
                           detail: "\(item.app), \(item.at.formatted(.relative(presentation: .named)))",
                           button: writing == item.id ? "Writing" : "Reply", strong: out.isEmpty) { answer(item) })
        }
        for item in store.openCommitments.filter({ ($0.due ?? .distantFuture) < Date().addingTimeInterval(86400) }).prefix(2) {
            out.append(Row(id: item.id.uuidString, icon: "checkmark", title: item.text, detail: item.due.map(Toolkit.stamp) ?? "", button: "Done") {
                store.complete(item.id)
                Task { await Planner.rebuild() }
            })
        }
        if out.count < 3, store.state.basket == nil, let usual = Ordering.due(store.state.orders) {
            out.append(Row(id: "usual", icon: "bag", title: "Time for \(usual.name)?", detail: "You buy it every \(usual.days) day\(usual.days == 1 ? "" : "s")", button: "Add") {
                Task {
                    let said = await Work.shared.run("Filling your basket") { await Shopper.shared.fill(usual.name) }
                    if store.state.basket == nil { Island.shared.hide(); problem = said } else { router.path.append(.basket) }
                }
            })
        }
        return Array(out.prefix(3))
    }

    private func answer(_ item: InboxItem) {
        guard writing == nil else { return }
        writing = item.id
        Task {
            do { reply = try await Replies.draft(item) } catch { reply = Replies.proposal(item, "") }
            writing = nil
        }
    }

    private var askBar: some View {
        GlassEffectContainer {
            HStack(spacing: 8) {
                Button { router.path.append(.chat) } label: {
                    Text("Ask Roamie").foregroundStyle(Look.muted).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain)
                MicButton(on: false) { router.wantsToTalk = true; router.path.append(.chat) }
            }
            .padding(.leading, 20).padding(6)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .padding(.horizontal, 20).padding(.bottom, 8)
    }
}

struct MicButton: View {
    var on: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: on ? "stop.fill" : "mic.fill").font(.title3).foregroundStyle(Look.onAccent).frame(width: 46, height: 46)
                .background(Look.accent, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Stop listening" : "Talk")
    }
}

// MARK: - Chat

struct ChatView: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var ear = Listener.shared
    @ObservedObject private var work = Work.shared
    @ObservedObject private var doer = Doer.shared
    @ObservedObject private var router = Router.shared
    @State private var draft = ""
    @State private var picking = false
    @State private var photo: PhotosPickerItem?
    @State private var choosingPhoto = false
    @State private var problem: String?
    @FocusState private var typing: Bool

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    if store.state.chat.isEmpty {
                        VStack(spacing: 12) {
                            Buddy().frame(width: 130, height: 130)
                            Text("Try “Open Zepto”, “Message Sam saying hi” or “Remind me to stretch in 10 minutes”.").foregroundStyle(Look.muted).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity).padding(.top, 60)
                    }
                    ForEach(store.state.chat) { TurnView(turn: $0).id($0.id) }
                    if let question = doer.question, !question.choices.isEmpty { choices(question.choices) }
                    ForEach(store.state.proposals) { ProposalCard(item: $0).card() }
                    if let title = work.title {
                        HStack(spacing: 12) {
                            Buddy(mood: .thinking).frame(width: 44, height: 44)
                            Text(title).foregroundStyle(Look.muted)
                            Spacer()
                            PillButton("Stop", quiet: true) { Task { await work.stop() } }
                        }
                        .id("work")
                    }
                }
                .padding(20)
            }
            .onChange(of: store.state.chat.last?.id) { _, last in
                if let last { withAnimation { scroll.scrollTo(last, anchor: .bottom) } }
            }
            .onAppear { if let last = store.state.chat.last?.id { scroll.scrollTo(last, anchor: .bottom) } }
        }
        .background(Look.back)
        .safeAreaInset(edge: .bottom) { bar }
        .toolbar(.hidden, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Menu {
                    Picker("Who answers", selection: $store.state.settings.brain) {
                        ForEach(BrainChoice.allCases) { Text($0.label).tag($0) }
                    }
                } label: {
                    HStack(spacing: 6) { Text(shortName).font(.headline); Image(systemName: "chevron.down").font(.caption) }
                }
                .accessibilityLabel("Who answers: \(store.state.settings.brain.label)")
            }
            ToolbarItem(placement: .topBarTrailing) { Button("New chat", systemImage: "plus") { store.state.chat = []; doer.dropQuestion() } }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.pdf, .plainText, .image]) { picked in
            if case .success(let url) = picked { give(url) }
        }
        .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, new in
            guard let new else { return }
            photo = nil
            digest { try await PageReader.read(try await new.loadTransferable(type: Data.self) ?? Data(), name: "Photo") }
        }
        .task(id: router.wantsToTalk) {
            guard router.wantsToTalk else { return }
            router.wantsToTalk = false
            if !ear.listening { talk() }
        }
        .problemAlert($problem)
    }

    private var shortName: String {
        switch store.state.settings.brain {
        case .apple: return "Apple's AI"
        case .chatGPT: return "ChatGPT"
        case .openAI: return "OpenAI"
        default: return store.state.settings.brain.label
        }
    }

    private var bar: some View {
        VStack(spacing: 8) {
            if let problem = ear.problem { Text(problem).font(.footnote).foregroundStyle(Look.warning) }
            if store.state.settings.brain == .chatGPT {
                HStack { Text("Using ChatGPT plan"); Link("Manage usage", destination: ChatGPTAccount.usagePage) }.font(.caption)
            }
            GlassEffectContainer {
                HStack(spacing: 4) {
                    Menu {
                        Button("Photo", systemImage: "photo") { choosingPhoto = true }
                        Button("File", systemImage: "doc") { picking = true }
                    } label: { Image(systemName: "plus").font(.title3).frame(width: 44, height: 44) }
                        .accessibilityLabel("Add a photo or file")
                    TextField(ear.listening ? "Listening" : "Ask Roamie", text: ear.listening ? $ear.words : $draft, axis: .vertical)
                        .lineLimit(1...6).focused($typing).padding(.vertical, 10)
                    if !ear.listening, !clean.isEmpty {
                        Button { send(clean, spoken: false) } label: {
                            Image(systemName: "arrow.up").font(.title3.bold()).foregroundStyle(Look.onAccent).frame(width: 46, height: 46).background(Look.accent, in: .circle)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Send")
                    } else {
                        MicButton(on: ear.listening) { talk() }
                    }
                }
                .padding(6)
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 30))
            }
            .disabled(work.isBusy)
        }
        .padding(.horizontal, 20).padding(.bottom, 8)
    }

    private var clean: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func talk() {
        if ear.listening { ear.stop(send: true); return }
        typing = false
        Speaker.shared.hush()
        Task { await ear.start { send($0, spoken: true) } }
    }

    private func send(_ text: String, spoken: Bool) {
        draft = ""
        Task {
            let reply = await Brain.ask(text)
            guard spoken else { return }
            // After a question Roamie listens for the answer by itself.
            let listen: () -> Void = { if doer.question != nil, !ear.listening, UIApplication.shared.applicationState == .active { talk() } }
            if store.state.settings.speakReplies { Speaker.shared.say(reply, then: listen) } else { listen() }
        }
    }

    private func choices(_ people: [Person]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(people.enumerated()), id: \.offset) { index, person in
                if index > 0 { Divider().overlay(Look.line) }
                Button { Speaker.shared.hush(); doer.choose(person) } label: {
                    HStack(spacing: 12) { IconTile(name: "person"); Words(person.name, person.ending) }.padding(14).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .card()
    }

    private func give(_ url: URL) {
        let allowed = url.startAccessingSecurityScopedResource()
        defer { if allowed { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { problem = "I couldn't open that file."; return }
        let name = url.lastPathComponent
        digest { try await PageReader.read(data, name: name) }
    }

    /// Whatever is typed goes along as the question, such as "make a PDF of this".
    private func digest(_ load: @escaping @MainActor () async throws -> Reading) {
        let asked = clean.isEmpty ? "What does this say?" : clean
        draft = ""
        Task { _ = await Brain.digest(asked, save: DocWish.read(asked).save, load) }
    }
}

struct TurnView: View {
    @EnvironmentObject private var store: Store
    let turn: ChatTurn
    @State private var correcting = false
    @State private var wrong = ""
    @State private var showUsed = false

    var body: some View {
        if turn.mine {
            Text(verbatim: turn.text).textSelection(.enabled).foregroundStyle(Look.onAccent)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(Look.accent, in: UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22, bottomTrailingRadius: 6, topTrailingRadius: 22))
                .frame(maxWidth: .infinity, alignment: .trailing).padding(.leading, 50)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(Block.read(turn.text).enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .heading(let words): Text(verbatim: words).font(.headline)
                    case .text(let words): Text(verbatim: words)
                    case .bullet(let words):
                        HStack(alignment: .firstTextBaseline, spacing: 10) { Text(verbatim: "•"); Text(verbatim: words) }
                            .accessibilityElement(children: .combine)
                    }
                }
                .foregroundStyle(Look.ink).textSelection(.enabled)
                if let doc = store.state.docs.first(where: { $0.id == turn.doc }) { DocRow(doc: doc).padding(14).card() }
                if let learned = store.state.facts.first(where: { $0.id == turn.learned }) {
                    HStack {
                        Image(systemName: "heart").accessibilityHidden(true)
                        Text("I'll remember: \(learned.text)")
                        Spacer()
                        Button("Undo") { store.forget(learned.id) }.underline()
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Look.accent).padding(14)
                    .background(Look.soft, in: .rect(cornerRadius: 20))
                }
                if let by = turn.by { feedback(by) }
            }
            .alert("What was wrong?", isPresented: $correcting) {
                TextField("Such as: shorter, no greeting", text: $wrong)
                Button("Remember that") { learn() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("I'll do it differently next time.") }
            .alert("What I had in mind", isPresented: $showUsed) { Button("OK") {} } message: { Text(memories.map(\.text).joined(separator: "\n")) }
        }
    }

    private var memories: [Fact] { store.state.facts.filter { (turn.used ?? []).contains($0.id) } }

    private func feedback(_ by: String) -> some View {
        HStack(spacing: 20) {
            if let good = turn.good {
                Text(good ? "Marked good" : "Marked not right")
            } else {
                Button("Good") { store.change(turn.id) { $0.good = true } }
                Button("Not right") { wrong = ""; correcting = true }
            }
            Spacer()
            if memories.isEmpty { Text(by).fontWeight(.regular) } else { Button("\(by), from memory") { showUsed = true }.fontWeight(.regular) }
        }
        .font(.footnote.weight(.semibold)).foregroundStyle(Look.muted).frame(minHeight: 32)
    }

    private func learn() {
        let lesson = store.state.settings.learning ? store.remember(wrong, origin: .corrected, isLesson: true) : nil
        store.change(turn.id) { $0.good = false; $0.learned = lesson?.id }
    }
}
