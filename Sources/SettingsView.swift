import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var chatGPT = ChatGPTAccount.shared
    @ObservedObject private var island = Island.shared
    @State private var connected: Set<Provider> = []
    @State private var erasing = false

    var body: some View {
        Form {
            Section {
                Picker("Who answers", selection: $store.state.settings.brain) {
                    ForEach(BrainChoice.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
                if store.state.settings.brain == .auto {
                    Picker("For research and long writing", selection: $store.state.settings.autoProvider) {
                        ForEach(Provider.allCases) { Text($0.label).tag($0) }
                    }
                }
                if let problem = LocalBrain.problem { Text(problem).foregroundStyle(Look.warning) }
            } header: { Text("Who answers") } footer: {
                Text("Apple's AI is free, works offline and keeps everything on this iPhone. Auto uses it first and asks an online AI for research and long writing.")
            }
            .listRowBackground(Look.card)
            Section {
                ForEach(Provider.allCases) { provider in
                    NavigationLink { ProviderView(provider: provider) } label: {
                        LabeledContent(BrainChoice(rawValue: provider.rawValue)?.label ?? provider.label,
                                       value: connected.contains(provider) ? "Connected" : "Not connected")
                    }
                }
            } header: { Text("AI accounts") } footer: {
                Text("An online AI receives your question, recent chat, reminders, the memories that fit the question, web pages you ask about and any calendar it looks up.")
            }
            .listRowBackground(Look.card)
            Section("Your day") {
                Toggle("Morning briefing", isOn: $store.state.settings.briefOn)
                if store.state.settings.briefOn { Stepper("At \(store.state.settings.briefHour):00", value: $store.state.settings.briefHour, in: 4...11) }
                Toggle("Evening look at tomorrow", isOn: $store.state.settings.wrapOn)
                if store.state.settings.wrapOn { Stepper("At \(store.state.settings.wrapHour):00", value: $store.state.settings.wrapHour, in: 16...23) }
                Picker("Before events", selection: $store.state.settings.headsUpMinutes) {
                    Text("Off").tag(0)
                    ForEach([5, 10, 15, 30, 60], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                NavigationLink { BusyView() } label: {
                    LabeledContent("When I'm busy", value: store.state.busy.isOn() ? "On" : "Off")
                }
            }
            .listRowBackground(Look.card)
            Section("Connect") {
                NavigationLink("Connect my apps") { ConnectView() }
                NavigationLink("Shops and spending limits") { ShopsView() }
                NavigationLink("What Roamie can do") { CanDoView() }
                Button("Ask for permissions again") {
                    Task { await PhoneData.shared.askForAccess(); await Planner.askForNotifications(); await Planner.rebuild() }
                }
            }
            .listRowBackground(Look.card)
            Section("You") {
                TextField("Your name", text: $store.state.settings.name)
                TextField("People who are always urgent (Mum, Sam)", text: $store.state.settings.people)
                TextField("Country code for WhatsApp numbers (91)", text: $store.state.settings.countryCode).keyboardType(.phonePad)
            }
            .listRowBackground(Look.card)
            Section {
                NavigationLink { VoiceView() } label: { LabeledContent("Voice", value: Speaker.voices().first { $0.id == (store.state.settings.voice ?? $0.id) }?.name ?? "Default") }
                Toggle("Speak replies when I talk", isOn: $store.state.settings.speakReplies)
                Toggle("Stay in the Dynamic Island", isOn: $store.state.settings.stayInIsland)
                    .onChange(of: store.state.settings.stayInIsland) { _, _ in Island.shared.rest() }
                if let problem = island.problem { Text(problem).font(.footnote).foregroundStyle(Look.warning) }
            } header: { Text("Voice and island") } footer: {
                Text("While Roamie is open, a bubble shows under the island. Leave the app and Roamie moves into the island itself: hold it, then tap Talk.")
            }
            .listRowBackground(Look.card)
            if !store.state.settings.whosWho.isEmpty {
                Section {
                    ForEach(store.state.settings.whosWho.sorted { $0.key < $1.key }, id: \.key) { word, person in
                        LabeledContent(word.capitalized, value: "\(person.name), \(person.ending)")
                            .swipeActions { Button("Forget", role: .destructive) { store.state.settings.whosWho[word] = nil } }
                    }
                } header: { Text("Who's who") } footer: { Text("Swipe to forget one, and I'll ask again.") }
                .listRowBackground(Look.card)
            }
            Section("Privacy") {
                NavigationLink { NoticingView() } label: {
                    LabeledContent("Noticing", value: store.state.settings.noticingPaused ? "Paused" : "\(store.state.settings.senses.count) on")
                }
                Toggle("Lock with Face ID", isOn: $store.state.settings.lock)
                Button("Erase everything", role: .destructive) { erasing = true }
            }
            .listRowBackground(Look.card)
        }
        .scrollContentBackground(.hidden)
        .background(Look.back)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refreshConnected() }
        .onChange(of: chatGPT.login) { _, _ in refreshConnected() }
        .onChange(of: store.state.settings) { _, _ in Task { await Planner.rebuild() } }
        .confirmationDialog("Erase chats, inbox, reminders, memories, diary, order history, AI keys and sign-ins? This can't be undone. Files you saved stay in the Files app.",
                            isPresented: $erasing, titleVisibility: .visible) {
            Button("Erase everything", role: .destructive) { erase() }
        }
    }

    private func refreshConnected() {
        chatGPT.load()
        connected = Set(Provider.allCases.filter { CloudBrain.isConnected($0) })
    }

    private func erase() {
        Task {
            for shop in Shop.allCases { await ShopLink.to(shop).signOut() }
            _ = await ChatGPTAccount.shared.signOut(forget: true)
            store.eraseEverything()
            connected = []
            Router.shared.path = []
            await Planner.rebuild()
        }
    }
}

struct VoiceView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var phase
    @State private var voices: [VoiceChoice] = []

    var body: some View {
        List {
            Section {
                ForEach(voices) { voice in
                    Button {
                        store.state.settings.voice = voice.id
                        Speaker.shared.say("Hi, I'm Roamie. This is how I sound.", using: voice.id)
                    } label: {
                        HStack {
                            Words(voice.name, "\(voice.label), \(Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language)")
                            if voice.id == (store.state.settings.voice ?? voices.first?.id) { Image(systemName: "checkmark").foregroundStyle(Look.accent) }
                        }
                    }
                }
            } footer: { Text(voices.contains { $0.quality > 1 } ? "Tap one to hear it." : "Only basic voices are on this iPhone, and they sound like a robot. Download a better one below.") }
                .listRowBackground(Look.card)
            Section("Get a natural voice, free") {
                Text("Open iOS Settings, Accessibility, Read & Speak (or Spoken Content), Voices, English.")
                Text("Pick a voice marked Premium or Enhanced, such as Ava or Zoe, and tap the download button.")
                Text("Come back here and choose it. Voices named Siri can't be used: Apple keeps those for itself.")
                Text("To hear Siri's own voice, say “Hey Siri, ask Roamie”. Siri then reads the answer.")
            }
            .listRowBackground(Look.card)
        }
        .roamieList()
        .navigationTitle("Voice")
        .onAppear { voices = Speaker.voices(fresh: true) }
        .onChange(of: phase) { _, now in if now == .active { voices = Speaker.voices(fresh: true) } }
    }
}

struct ShopsView: View {
    @EnvironmentObject private var store: Store
    @State private var signedIn: Set<Shop> = []
    @State private var busy = false
    @State private var problem: String?
    @State private var tools: String?

    var body: some View {
        Form {
            Section {
                account(.instamart)
            } footer: { Text("You sign in on Swiggy's own page. Roamie can fill your basket, and orders only when you tap Place order.") }
                .listRowBackground(Look.card)
            Section {
                account(.zepto)
                if signedIn.contains(.zepto) {
                    Button("Get Zepto's tool list") { run { tools = try await ShopLink.zepto.toolList() } }
                    if let tools { ShareLink("Share the list", item: tools) }
                }
            } footer: { Text("Roamie can't order from Zepto yet: Zepto doesn't publish how its tools work. This list is what's needed to add it. Until then, Roamie opens Zepto at your item.") }
                .listRowBackground(Look.card)
            Section {
                Stepper("₹\(store.state.settings.orderLimit) for one order", value: $store.state.settings.orderLimit, in: 100...10000, step: 100)
                Stepper("₹\(store.state.settings.dayLimit) for one day", value: $store.state.settings.dayLimit, in: 100...20000, step: 100)
            } header: { Text("Never spend more than") }
                .listRowBackground(Look.card)
            if busy { ProgressView().listRowBackground(Look.card) }
        }
        .scrollContentBackground(.hidden)
        .background(Look.back)
        .navigationTitle("Shops")
        .disabled(busy)
        .onAppear { refresh() }
        .problemAlert($problem)
    }

    @ViewBuilder private func account(_ shop: Shop) -> some View {
        LabeledContent(shop.label, value: signedIn.contains(shop) ? "Signed in" : "Not signed in")
        if signedIn.contains(shop) {
            Button("Sign out", role: .destructive) { run { await ShopLink.to(shop).signOut() } }
        } else {
            Button("Sign in") { run { try await ShopLink.to(shop).signIn() } }
        }
    }

    private func refresh() { signedIn = Set(Shop.allCases.filter { ShopLink.to($0).isSignedIn }) }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        Task {
            do { try await work() } catch { problem = error.localizedDescription }
            busy = false
            refresh()
        }
    }
}

/// Labels in Apple's Shortcuts app may differ a little by iOS version.
struct ConnectView: View {
    var body: some View {
        List {
            section("WhatsApp messages", [
                "In WhatsApp, open Settings, Notifications and turn on Show Preview.",
                "In Shortcuts, open Automation, tap +, choose Notification and pick WhatsApp. This needs iOS 27.",
                "Set it to run without asking.",
                "Add the action Give Roamie a Notification.",
                "Set From to the notification's title and Message to its message.",
                "Ask someone to message you, then check the Inbox tab.",
            ], "Repeat for any app you care about. Don't pick Roamie itself, your bank or an authenticator.")
            section("Busy replies", [
                "Do this once for each person, after adding them under When I'm busy.",
                "Make a Notification automation for WhatsApp where the title contains their name. Set it to run without asking.",
                "Add Should Roamie Reply? and give it the notification's title and message.",
                "Add If: the result is not No.",
                "Inside it, add WhatsApp's Send Message, with the result as the message and this one person as the recipient.",
                "Have them call, miss it, and see if the reply goes with the phone locked.",
            ], "If WhatsApp asks for a tap each time, iOS won't let it send alone. Use Messages' Send Message instead, or reply by hand.")
            section("Phone settings", [
                "Make a shortcut called exactly \(PhoneControl.shortcut) that receives text.",
                "Add an If for each command you want, such as: if the input is Low Power Mode on, then Set Low Power Mode, on.",
                "The commands end in on or off: \(PhoneControl.switches.joined(separator: ", ")). Brightness and Volume end in a number from 0 to 100.",
            ], "Roamie shows a card first. The Shortcuts app opens for a moment when you tap it.")
            section("Share a page or file", [
                "Make a shortcut that accepts Safari web pages, PDFs, images and text from the Share Sheet.",
                "Add Give Roamie a Page or File. For a web page, put the shortcut's input in Web page. For anything else, put it in File.",
                "Add Show Result.",
            ], "Two shortcuts, one for pages and one for files, is the simplest way.")
            section("Show Roamie any screen", [
                "Make a shortcut with Take Screenshot, then Show Roamie a Screenshot, then Show Result.",
                "Put it on the Action button, or in Settings, Accessibility, Touch, Back Tap.",
            ])
            section("What I'm doing", [
                "First turn on Apps I open, or My day, under Noticing.",
                "In Shortcuts, make an App automation for an app being opened, and one for closed.",
                "Add Tell Roamie What I'm Doing with that app's name.",
                "For charging, alarms or Focus, choose Something else and type what happened.",
            ])
            section("Siri and widgets", [
                "Say “Hey Siri, ask Roamie”, “Roamie briefing”, “Add a Roamie reminder” or “Stop Roamie”.",
                "For one question with another AI, say “Ask Roamie with Claude”, ChatGPT or Gemini.",
                "Hold the Home Screen, tap Edit, Add Widget, Roamie. The microphone can also go in Control Center.",
            ])
        }
        .roamieList()
        .navigationTitle("Connect my apps")
    }

    private func section(_ title: String, _ steps: [String], _ note: String = "") -> some View {
        Section {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(index + 1)").font(.subheadline.bold()).foregroundStyle(Look.accent)
                    Text(step)
                }
                .accessibilityElement(children: .combine)
            }
        } header: { Text(title) } footer: { if !note.isEmpty { Text(note) } }
            .listRowBackground(Look.card)
    }
}
