import LocalAuthentication
import SwiftUI

@main
struct RoamieApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var store = Store.shared
    @StateObject private var gate = Gate()

    init() {
        Planner.setUp()
        CallWatcher.shared.start()
        Island.shared.clearOld()
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if store.state.settings.lock && !gate.open {
                    LockView(gate: gate)
                } else if !store.state.settings.welcomed {
                    WelcomeView()
                } else {
                    MainView()
                }
            }
            .environmentObject(store)
            .tint(Look.accent)
            .onOpenURL { Router.shared.open($0) }
        }
        .onChange(of: phase) { _, now in
            switch now {
            case .active:
                if store.readOnly { store.reload() }
                // The basket may change from here on, so an offer with the old total must not stay up.
                if Island.shared.isWaiting { Island.shared.hide() }
                // Started now, while iOS allows it, so it's in the island the moment they leave.
                if !Work.shared.isBusy, !Listener.shared.listening, Island.shared.here == nil { Island.shared.rest() }
                Task { await PhoneData.shared.loadNames() }
                Files.tidyList()
                Task { await Planner.rebuild() }
            case .inactive: // while iOS still lets the app start something in the island
                Shopper.shared.offerInIsland()
            case .background:
                gate.open = false
                Planner.scheduleBackgroundRefresh()
            default: break
            }
        }
        .backgroundTask(.appRefresh(Planner.refreshID)) {
            await Planner.scheduleBackgroundRefresh()
            await Planner.rebuild()
        }
    }
}

/// Where the app is. Links from the widgets and the island only move between screens; they never do anything else.
@MainActor
final class Router: ObservableObject {
    enum Page: String, Hashable { case chat, basket, settings, busy, canDo, noticing }
    enum Tab: String, Hashable { case home, inbox, files, mind }
    static let shared = Router()
    @Published var tab = Tab.home
    @Published var path: [Page] = []
    /// Set when the microphone should start as soon as the chat is showing.
    @Published var wantsToTalk = false

    func open(_ page: Page) {
        tab = .home
        if path.last != page { path = [page] }
    }

    func talk() {
        wantsToTalk = true
        open(.chat)
    }

    func open(_ url: URL) {
        guard url.scheme == "roamie", let host = url.host else { return }
        if let page = Page(rawValue: host) { open(page) }
        if let tab = Tab(rawValue: host) { path = []; self.tab = tab }
    }
}

@MainActor
final class Gate: ObservableObject {
    @Published var open = false

    func unlock() async {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { open = true; return } // no passcode set
        open = (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Open your inbox and chat")) ?? false
    }
}

struct LockView: View {
    @ObservedObject var gate: Gate
    var body: some View {
        VStack(spacing: 24) {
            Buddy(mood: .asleep).frame(width: 160, height: 160)
            PillButton("Unlock Roamie") { Task { await gate.unlock() } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.back)
        .task { await gate.unlock() }
    }
}

struct MainView: View {
    @ObservedObject private var router = Router.shared

    var body: some View {
        TabView(selection: $router.tab) {
            Tab("Home", systemImage: "house", value: Router.Tab.home) { HomeView() }
            Tab("Inbox", systemImage: "tray", value: Router.Tab.inbox) { InboxView() }
            Tab("Files", systemImage: "folder", value: Router.Tab.files) { FilesView() }
            Tab("Mind", systemImage: "heart", value: Router.Tab.mind) { MindView() }
        }
        .overlay { IslandBubble() }
    }
}

/// The character, alive: it blinks, and moves a little while it works. Still when Reduce Motion is on.
struct Buddy: View {
    var mood: Mood = .calm
    @Environment(\.accessibilityReduceMotion) private var still

    private var moves: Bool { !still && mood != .asleep }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !moves)) { timeline in
            Canvas { context, size in
                let time = timeline.date.timeIntervalSinceReferenceDate
                let blink = moves && time.truncatingRemainder(dividingBy: 4.3) < 0.13
                let speed = mood == .thinking || mood == .listening ? 5.0 : 1.6
                Face.draw(context, size, mood: mood, blink: blink, shadow: true, lift: moves ? CGFloat(3 + sin(time * speed) * 3) : 0)
            }
        }
        .accessibilityLabel("Roamie")
        .accessibilityValue(spoken)
    }

    private var spoken: String {
        switch mood {
        case .calm: return ""
        case .listening: return "Listening"
        case .thinking: return "Working on it"
        case .done: return "Done"
        case .needsYou: return "Waiting for you"
        case .asleep: return "Asleep"
        }
    }
}
