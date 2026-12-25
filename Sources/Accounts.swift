// Connecting an online AI, and the first launch.
import SwiftUI

/// Connect, change or disconnect one online AI.
struct ProviderView: View {
    let provider: Provider
    @EnvironmentObject private var store: Store
    @ObservedObject private var chatGPT = ChatGPTAccount.shared
    @State private var key = ""
    @State private var hasKey = false
    @State private var busy = false
    @State private var message: String?
    @State private var welcome = false
    @State private var planModels: [PlanModel] = []

    private struct PlanModel: Identifiable { let id: String; let name: String }

    private var model: Binding<String> {
        Binding(get: { store.state.settings.model(for: provider) },
                set: { store.state.settings.models[provider.rawValue] = $0 == provider.defaultModel ? nil : $0 })
    }

    private var mayRead: Binding<Bool> {
        Binding(get: { store.state.settings.mayReadPrivate.contains(provider) },
                set: { on in
                    if on { store.state.settings.mayReadPrivate.insert(provider) } else { store.state.settings.mayReadPrivate.remove(provider) }
                })
    }

    var body: some View {
        Form {
            if provider == .chatGPT { planSection } else { keySection }
            if let message { Section { Text(message).foregroundStyle(Look.warning) } }
            Section("Model") {
                if planModels.isEmpty {
                    TextField(provider.defaultModel, text: model).textInputAutocapitalization(.never).autocorrectionDisabled()
                } else {
                    Picker("Model", selection: model) {
                        ForEach(planModels) { Text($0.name).tag($0.id) }
                    }
                }
            }
            Section {
                Toggle("May read messages and contacts", isOn: mayRead)
            } footer: {
                Text("Off: anything about your messages or contacts is answered by Apple's AI on this iPhone.")
            }
        }
        .navigationTitle(provider.label)
        .task {
            hasKey = Keychain.key(for: provider) != nil
            if provider == .chatGPT { chatGPT.load(); await loadPlanModels() }
        }
        .alert("You're using your ChatGPT plan", isPresented: $welcome) {
            Button("Got it") {}
        } message: {
            Text("Questions you send to ChatGPT in Roamie use your ChatGPT plan. You can manage usage in ChatGPT settings.")
        }
    }

    // MARK: ChatGPT plan

    @ViewBuilder private var planSection: some View {
        Section {
            if chatGPT.mayUsePlan {
                LabeledContent("Using ChatGPT plan", value: chatGPT.login.email ?? "Signed in")
                Link("Manage usage", destination: ChatGPTAccount.usagePage)
                Button("Sign out", role: .destructive) {
                    run {
                        planModels = []
                        if await !chatGPT.signOut() { message = "Signed out here, but ChatGPT couldn't be told. You can also disconnect Roamie in ChatGPT Settings." }
                    }
                }
            } else {
                Button("Continue with ChatGPT") { signIn(another: false) }
                if chatGPT.login.clientID != nil { Button("Use a different ChatGPT account") { signIn(another: true) } }
            }
            if busy { ProgressView() }
        } footer: {
            Text("Uses the AI included in your ChatGPT plan instead of an API key. OpenAI decides which plans can do this. Roamie can't see your ChatGPT chats.")
        }
        .disabled(busy)
    }

    private func signIn(another: Bool) {
        run {
            do {
                try await chatGPT.signIn(anotherAccount: another)
                await loadPlanModels()
                welcome = true
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func loadPlanModels() async {
        guard chatGPT.mayUsePlan, let found = try? await chatGPT.models(), let first = found.first else { return }
        planModels = found.map { PlanModel(id: $0.id, name: $0.name) }
        // A plan may not include the usual model.
        if !found.contains(where: { $0.id == model.wrappedValue }) { model.wrappedValue = first.id }
    }

    private func run(_ work: @escaping @MainActor () async -> Void) {
        busy = true
        message = nil
        Task { await work(); busy = false }
    }

    // MARK: API keys

    private var keyHelp: (text: String, link: URL) {
        switch provider {
        case .claude:
            return ("Claude's normal sign-in can't be used by other apps, so this needs an API key. Usage is billed to your Claude Console account. Max, Ultra and Team plans include monthly API credits, claimed on claude.ai under Settings > Billing.",
                    URL(string: "https://platform.claude.com/keys/api-keys")!)
        case .gemini:
            return ("Gemini needs an API key from Google AI Studio. There is a free tier, but Google may use what you send on it to improve its products. The free tier can't search the web here.",
                    URL(string: "https://aistudio.google.com/apikey")!)
        case .openAI, .chatGPT:
            return ("Billed to your OpenAI account for each use. To use your ChatGPT plan instead, go back and choose ChatGPT.",
                    URL(string: "https://platform.openai.com/api-keys")!)
        }
    }

    @ViewBuilder private var keySection: some View {
        Section {
            if hasKey {
                Text("Connected")
                Button("Remove key", role: .destructive) { Keychain.setKey(nil, for: provider); hasKey = false }
            } else {
                SecureField("Paste your API key", text: $key)
                Button("Save") {
                    Keychain.setKey(key, for: provider)
                    key = ""
                    hasKey = Keychain.key(for: provider) != nil
                }
                .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Link("Get a key", destination: keyHelp.link)
            }
        } footer: { Text(keyHelp.text) }
    }
}

struct WelcomeView: View {
    @EnvironmentObject private var store: Store
    @State private var busy = false

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Buddy().frame(width: 160, height: 160)
            Text("Hi, I'm Roamie").font(.largeTitle.bold())
            Text("I look after your day, remember your promises and learn how you like things. Next, iOS will ask what I may read. You can say no to any of it.")
                .multilineTextAlignment(.center)
            TextField("Your name", text: $store.state.settings.name).textFieldStyle(.roundedBorder).textContentType(.givenName)
            Spacer()
            Button {
                busy = true
                Task {
                    await Planner.askForNotifications()
                    await PhoneData.shared.askForAccess()
                    await Planner.rebuild()
                    store.state.settings.welcomed = true
                }
            } label: { Text("Get started").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(busy)
        }
        .padding(28)
    }
}
