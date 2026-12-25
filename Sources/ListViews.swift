// Inbox, Files and Mind.
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Inbox

struct InboxView: View {
    @EnvironmentObject private var store: Store
    @State private var importing = false
    @State private var working = false
    @State private var result: String?
    @State private var search = ""
    @State private var reply: Proposal?
    @State private var writing: UUID?

    private var shown: [InboxItem] {
        search.isEmpty ? store.state.inbox : store.state.inbox.filter { "\($0.title) \($0.message) \($0.app)".localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        NavigationStack {
            List {
                let waiting = shown.filter { $0.needsReply && !$0.handled }
                let rest = shown.filter { !($0.needsReply && !$0.handled) }
                if !waiting.isEmpty { Section("Waiting for you") { ForEach(waiting) { row($0, waiting: true) } } }
                if !rest.isEmpty { Section("Nothing to do") { ForEach(rest) { row($0, waiting: false) } } }
            }
            .roamieList()
            .overlay {
                if store.state.inbox.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing here yet", systemImage: "tray")
                    } description: {
                        Text("Connect WhatsApp in Settings and messages will show up here.")
                    } actions: { PillButton("Open Settings") { Router.shared.open(.settings) } }
                } else if shown.isEmpty { ContentUnavailableView.search(text: search) }
            }
            .navigationTitle("Inbox")
            .searchable(text: $search)
            .toolbar { Button("Read a WhatsApp export", systemImage: "doc.text.magnifyingglass") { importing = true }.disabled(working) }
            .overlay { if working { ProgressView("Reading the chat").padding().background(.regularMaterial, in: .rect(cornerRadius: 16)) } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText]) { picked in read(picked) }
            .sheet(item: $reply) { DraftView(item: $0) }
            .alert("WhatsApp chat", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
                Button("OK") {}
            } message: { Text(result ?? "") }
        }
    }

    private func row(_ item: InboxItem, waiting: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.title.isEmpty ? item.app : item.title).font(.body.weight(.semibold))
                if item.urgency == .high { Text("Urgent").font(.footnote.weight(.semibold)).foregroundStyle(Look.warning) }
                Spacer()
                Text("\(item.app), \(when(item.at))").font(.footnote).foregroundStyle(Look.muted)
            }
            Text(item.message).lineLimit(4)
            if waiting {
                HStack {
                    if item.app != "Phone" && !item.title.isEmpty {
                        PillButton(writing == item.id ? "Writing" : "Draft a reply") { answer(item) }
                    }
                    PillButton("Handled", quiet: true) { store.setHandled(item.id) }
                }
                .padding(.top, 4)
            }
        }
        .foregroundStyle(Look.ink)
        .listRowBackground(Look.card)
        .swipeActions {
            Button("Delete", role: .destructive) { store.state.inbox.removeAll { $0.id == item.id } }
            Button("Remind me") {
                store.addCommitment("Reply to \(item.title) (\(item.app))", due: Date().addingTimeInterval(3600))
                Task { await Planner.rebuild() }
            }
        }
    }

    private func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? Brief.time(date) : date.formatted(.dateTime.weekday(.abbreviated).day())
    }

    private func answer(_ item: InboxItem) {
        guard writing == nil else { return }
        writing = item.id
        Task {
            do { reply = try await Replies.draft(item) } catch { reply = Replies.proposal(item, "") } // write it yourself
            writing = nil
        }
    }

    private func read(_ picked: Swift.Result<URL, Error>) {
        guard case .success(let url) = picked else { return }
        let allowed = url.startAccessingSecurityScopedResource()
        let text = try? String(contentsOf: url, encoding: .utf8)
        if allowed { url.stopAccessingSecurityScopedResource() }
        let lines = WhatsAppExport.parse(text ?? "")
        guard !lines.isEmpty else { result = "That doesn't look like a WhatsApp export. Pick the _chat.txt file."; return }
        working = true
        Task {
            // The newest lines that fit the on-device model's memory.
            var recent: [String] = []
            var size = 0
            for line in lines.reversed() {
                let row = "\(line.time) \(line.sender): \(line.text.prefix(300))"
                size += row.count
                if size > 4200 { break }
                recent.insert(row, at: 0)
            }
            let answer = await Brain.ask("Summarise this chat. List anything I promised and anything I still need to answer.",
                                         untrusted: recent.joined(separator: "\n"))
            working = false
            result = "Read the last \(recent.count) of \(lines.count) messages.\n\n\(answer)"
        }
    }
}

// MARK: - Files

struct DocRow: View {
    let doc: Doc
    private var badge: (String, UInt32) {
        switch doc.kind {
        case .pdf: return ("PDF", 0xD9472B)
        case .summary: return ("Sum", 0x0B7A60)
        case .note: return ("Note", 0x2F6BDB)
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Text(badge.0).font(.caption2.bold()).foregroundStyle(.white).frame(width: 40, height: 50)
                .background(Color(uiColor: Look.rgb(badge.1)), in: .rect(cornerRadius: 8)).accessibilityHidden(true)
            Words(doc.title, detail)
            ShareLink(item: Files.url(doc)) { Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44) }
                .buttonStyle(.borderless).accessibilityLabel("Share \(doc.title)")
        }
    }

    private var detail: String {
        let from = URL(string: doc.source).flatMap(\.host) ?? doc.source
        return from + (doc.pages.map { ", \($0) page\($0 == 1 ? "" : "s")" } ?? "")
    }
}

struct FilesView: View {
    @EnvironmentObject private var store: Store
    @State private var kind: DocKind?
    @State private var search = ""
    @State private var preview: URL?
    @State private var renaming: Doc?
    @State private var name = ""
    @State private var deleting: Doc?
    @State private var problem: String?

    private var shown: [Doc] {
        store.state.docs.filter { doc in
            (kind == nil || doc.kind == kind) && (search.isEmpty || "\(doc.title) \(doc.source) \(doc.summary)".localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("Show", selection: $kind) {
                    Text("All").tag(DocKind?.none)
                    ForEach(DocKind.allCases, id: \.self) { Text($0.folder).tag(DocKind?.some($0)) }
                }
                .pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                Section {
                    ForEach(shown) { doc in
                        Button { open(doc) } label: { DocRow(doc: doc) }
                            .buttonStyle(.plain).listRowBackground(Look.card)
                            .swipeActions {
                                Button("Delete") { deleting = doc }.tint(.red)
                                Button("Rename") { name = doc.title; renaming = doc }
                            }
                            .contextMenu {
                                Button("Rename", systemImage: "pencil") { name = doc.title; renaming = doc }
                                Button("Delete", systemImage: "trash", role: .destructive) { deleting = doc }
                            }
                    }
                    if shown.isEmpty { Text("Paste a link in the chat and say “make a PDF of this”.").foregroundStyle(Look.muted).listRowBackground(Look.card) }
                } footer: {
                    Text("Also in the Files app, under On My iPhone, Roamie. Deleting Roamie deletes them.")
                }
                Section {
                    NavigationLink { FolderView() } label: { Words("Tidy a folder", "Sort loose files by kind. You see the plan first.") }.listRowBackground(Look.card)
                }
            }
            .roamieList()
            .navigationTitle("Files")
            .searchable(text: $search)
            .quickLookPreview($preview)
            .onAppear { Files.tidyList() }
            .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { doc in
                TextField("Name", text: $name)
                Button("Save") { attempt { try Files.rename(doc, to: name) } }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete this file? This can't be undone.", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible, presenting: deleting) { doc in
                Button("Delete \(doc.title)", role: .destructive) { attempt { try Files.delete(doc) } }
            }
            .problemAlert($problem)
        }
    }

    private func open(_ doc: Doc) {
        if Files.exists(doc) { preview = Files.url(doc) } else { problem = "That file isn't there any more."; Files.tidyList() }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { problem = error.localizedDescription }
    }
}

struct FolderView: View {
    @EnvironmentObject private var store: Store
    @State private var picking = false
    @State private var plan: [FileMove]?
    @State private var said: String?
    @State private var problem: String?

    var body: some View {
        List {
            Section {
                Button(Folder.name.map { "Folder: \($0)" } ?? "Pick a folder") { picking = true }
                if store.state.folder != nil { Button("See the plan") { look() } }
            } footer: { Text("Roamie can only see the folder you pick. It never writes over or deletes a file.") }
                .listRowBackground(Look.card)
            if let plan {
                Section(plan.isEmpty ? "Nothing to tidy" : "\(plan.count) file\(plan.count == 1 ? "" : "s") would move") {
                    ForEach(plan) { Words($0.from, "To \($0.to.split(separator: "/").first ?? "")") }
                    if !plan.isEmpty {
                        Button("Move them") {
                            attempt {
                                let moved = try Folder.apply(plan)
                                said = "Moved \(moved) of \(plan.count)."
                            }
                            self.plan = nil
                        }
                        .fontWeight(.semibold)
                    }
                }
                .listRowBackground(Look.card)
            }
            if let said { Text(said).listRowBackground(Look.card) }
            if !store.state.lastTidy.isEmpty {
                Button("Undo, put \(store.state.lastTidy.count) back") {
                    attempt {
                        let back = try Folder.undo()
                        said = "Put \(back) back."
                    }
                }
                .listRowBackground(Look.card)
            }
        }
        .roamieList()
        .navigationTitle("Tidy a folder")
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { picked in
            if case .success(let url) = picked { attempt { try Folder.choose(url) }; look() }
        }
        .problemAlert($problem)
    }

    private func look() { said = nil; attempt { plan = try Folder.plan() } }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { problem = error.localizedDescription }
    }
}

// MARK: - Mind

struct MindView: View {
    enum Part: String, CaseIterable { case learned = "Learned", promises = "Promises", diary = "Diary" }
    @EnvironmentObject private var store: Store
    @State private var part = Part.learned
    @State private var search = ""
    @State private var editing: Fact?
    @State private var adding = false
    @State private var addingFact = false
    @State private var text = ""

    private func match(_ words: String) -> Bool { search.isEmpty || words.localizedCaseInsensitiveContains(search) }

    var body: some View {
        NavigationStack {
            List {
                Picker("Show", selection: $part) { ForEach(Part.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).listRowBackground(Color.clear).listRowInsets(EdgeInsets())
                switch part {
                case .learned: learned
                case .promises: promises
                case .diary: diary
                }
                NavigationLink { NoticingView() } label: {
                    Label(noticing, systemImage: "eye").font(.body.weight(.semibold)).foregroundStyle(Look.accent)
                }
                .listRowBackground(Look.soft)
            }
            .roamieList()
            .navigationTitle("Mind")
            .searchable(text: $search)
            .toolbar {
                Button(store.state.settings.learning ? "Pause" : "Resume") { store.state.settings.learning.toggle() }
                    .accessibilityLabel(store.state.settings.learning ? "Pause learning" : "Resume learning")
                Button("Add", systemImage: "plus") { if part == .promises { adding = true } else { text = ""; addingFact = true } }
            }
            .sheet(isPresented: $adding) { AddReminderView() }
            .alert("Tell Roamie something", isPresented: $addingFact) {
                TextField("Such as: I'm vegetarian", text: $text)
                Button("Remember it") { store.remember(text, origin: .told) }
                Button("Cancel", role: .cancel) {}
            }
            .alert("Correct this", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { fact in
                TextField("What's true", text: $text)
                Button("Save") { change(fact) }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private var noticing: String {
        if store.state.settings.senses.isEmpty { return "Noticing is off" }
        return store.state.settings.noticingPaused ? "Noticing is paused" : "Noticing is on"
    }

    @ViewBuilder private var learned: some View {
        let known = store.state.facts.reversed().filter { !$0.isGuess && match($0.text) }
        let lessons = known.filter { $0.isLesson == true }, facts = known.filter { $0.isLesson != true }
        if !store.state.settings.learning { Text("Learning is paused. I won't remember anything new.").listRowBackground(Look.card) }
        ForEach(store.state.facts.filter(\.isGuess)) { guess in
            Section("Is this right?") {
                VStack(alignment: .leading, spacing: 10) {
                    Words(guess.text + "?", "A guess, from what I noticed")
                    HStack {
                        PillButton("Yes, true") { settle(guess) }
                        PillButton("No, forget it", quiet: true) { store.forget(guess.id) }
                    }
                }
            }
            .listRowBackground(Look.card)
        }
        if !lessons.isEmpty { Section("Learned from you") { ForEach(lessons) { row($0) } }.listRowBackground(Look.card) }
        if !facts.isEmpty { Section("About you") { ForEach(facts) { row($0) } }.listRowBackground(Look.card) }
        if known.isEmpty && search.isEmpty {
            Text("Nothing yet. Say “Remember I'm vegetarian”, or “Shorter answers next time”.").foregroundStyle(Look.muted).listRowBackground(Look.card)
        }
    }

    private func row(_ fact: Fact) -> some View {
        Button { text = fact.text; editing = fact } label: {
            HStack {
                Words(fact.text, (fact.origin ?? .told).label + (fact.at.map { ", " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""))
                if fact.pinned == true { Image(systemName: "pin.fill").foregroundStyle(Look.accent).accessibilityLabel("Pinned") }
            }
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button("Forget", role: .destructive) { store.forget(fact.id) }
            Button(fact.pinned == true ? "Unpin" : "Pin") { edit(fact.id) { $0.pinned = !($0.pinned ?? false) } }.tint(Look.accent)
        }
    }

    private func edit(_ id: UUID, _ change: (inout Fact) -> Void) {
        guard let index = store.state.facts.firstIndex(where: { $0.id == id }) else { return }
        change(&store.state.facts[index])
    }

    private func settle(_ guess: Fact) { edit(guess.id) { $0.origin = .told; $0.at = Date() } }

    private func change(_ fact: Fact) {
        let words = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
        guard !words.isEmpty, !Triage.isSecret(words) else { return }
        edit(fact.id) { $0.text = words; $0.at = Date() }
    }

    @ViewBuilder private var promises: some View {
        let open = store.openCommitments.filter { match($0.text) }
        if open.isEmpty { Text("Nothing open. Say “Remind me to stretch in 10 minutes”.").foregroundStyle(Look.muted).listRowBackground(Look.card) }
        ForEach(open) { CommitmentRow(item: $0) }.listRowBackground(Look.card)
    }

    @ViewBuilder private var diary: some View {
        let days = store.state.diary.filter { match($0.text) }
        if days.isEmpty { Text("Turn on Noticing and I'll keep a short diary, on this iPhone only.").foregroundStyle(Look.muted).listRowBackground(Look.card) }
        ForEach(days) { day in
            Words(When.parse(day.id)?.formatted(date: .complete, time: .omitted) ?? day.id, day.text)
                .swipeActions { Button("Delete", role: .destructive) { store.state.diary.removeAll { $0.id == day.id } } }
        }
        .listRowBackground(Look.card)
    }
}

struct CommitmentRow: View {
    @EnvironmentObject private var store: Store
    let item: Commitment

    var body: some View {
        HStack {
            Button {
                store.complete(item.id)
                Task { await Planner.rebuild() }
            } label: {
                Image(systemName: "circle").font(.title2).foregroundStyle(Look.accent).frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mark \(item.text) done")
            VStack(alignment: .leading) {
                Text(item.text)
                if let due = item.due {
                    Text(Toolkit.stamp(due) + (item.repeats.map { ", \($0.rawValue)" } ?? ""))
                        .font(.subheadline).foregroundStyle(due < Date() ? Look.warning : Look.muted)
                }
            }
        }
        .swipeActions {
            Button("Delete", role: .destructive) {
                store.drop(item.id)
                Task { await Planner.rebuild() }
            }
        }
    }
}

struct AddReminderView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var timed = true
    @State private var due = Date().addingTimeInterval(3600)
    @State private var rule: Repeat?

    var body: some View {
        NavigationStack {
            Form {
                TextField("What do you need to do?", text: $text)
                Toggle("At a time", isOn: $timed)
                if timed {
                    DatePicker("When", selection: $due, in: Date()...)
                    Picker("Repeat", selection: $rule) {
                        Text("Never").tag(Repeat?.none)
                        ForEach(Repeat.allCases, id: \.self) { Text($0.rawValue.capitalized).tag(Repeat?.some($0)) }
                    }
                }
            }
            .navigationTitle("New reminder")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.addCommitment(text, due: timed ? due : nil, repeats: timed ? rule : nil)
                        Task { await Planner.rebuild() }
                        dismiss()
                    }
                    .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

struct NoticingView: View {
    @EnvironmentObject private var store: Store

    private func isOn(_ sense: Sense) -> Binding<Bool> {
        Binding(get: { store.state.settings.senses.contains(sense) },
                set: { if $0 { store.state.settings.senses.insert(sense) } else { store.state.settings.senses.remove(sense) } })
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    Buddy(mood: store.state.settings.noticingPaused || store.state.settings.senses.isEmpty ? .asleep : .calm).frame(width: 72, height: 72)
                    Words("Kept on this iPhone for 7 days, then deleted.", "Never sent to an online AI.")
                }
                .listRowBackground(Color.clear)
            }
            Section {
                ForEach(Sense.allCases) { sense in Toggle(isOn: isOn(sense)) { Words(sense.label, sense.about) } }
            } footer: { Text("Apps and My day need an automation in Shortcuts. See Settings, Connect my apps.") }
                .listRowBackground(Look.card)
            Section("Last 7 days") {
                if store.state.moments.isEmpty { Text("Nothing noticed.").foregroundStyle(Look.muted) }
                ForEach(store.state.moments.reversed()) { moment in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text(Calendar.current.isDateInToday(moment.at) ? Brief.time(moment.at) : Toolkit.stamp(moment.at)).foregroundStyle(Look.muted).font(.subheadline)
                        Text(moment.text)
                    }
                    .swipeActions { Button("Delete", role: .destructive) { store.state.moments.removeAll { $0.id == moment.id } } }
                }
                if !store.state.moments.isEmpty { Button("Delete all of it", role: .destructive) { store.state.moments = [] } }
            }
            .listRowBackground(Look.card)
        }
        .roamieList()
        .navigationTitle("Noticing")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button(store.state.settings.noticingPaused ? "Resume" : "Pause") { store.state.settings.noticingPaused.toggle() } }
    }
}
