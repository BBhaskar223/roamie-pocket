// Shows what Roamie is really doing in the Dynamic Island, and keeps track of the job so Stop can stop it.
// iOS never shows an app's own activity in the island while that app is open, so inside Roamie a small black bubble
// grows out of the island instead (IslandBubble).
import ActivityKit
import SwiftUI
import UIKit

@MainActor
final class Island: ObservableObject {
    static let shared = Island()
    /// What the bubble inside the app shows. nil hides it.
    @Published private(set) var here: RoamieActivity.ContentState?
    /// Why iOS wouldn't show it, for Settings.
    @Published private(set) var problem: String?
    private var activity: Activity<RoamieActivity>?
    private var queue: Task<Void, Never>?
    private var fading: Task<Void, Never>?
    /// Showing something that waits for a tap, so an ordinary "Done" shouldn't replace it.
    private(set) var isWaiting = false

    private var stays: Bool { Store.shared.state.settings.stayInIsland }

    /// Anything left over from a run that iOS ended is no longer true.
    func clearOld() {
        for old in Activity<RoamieActivity>.activities where old.id != activity?.id {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func show(_ mood: Mood, _ title: String, _ detail: String = "", short: String = "", progress: Double? = nil,
              buttons: RoamieActivity.Buttons = .stop) {
        fading?.cancel()
        isWaiting = buttons == .review || buttons == .order
        let state = Self.state(mood, title, detail, short, progress, buttons)
        here = state
        // Marked as out of date if nothing updates it, so it never keeps claiming to be busy.
        put(state, stale: Date().addingTimeInterval(buttons == .order ? 900 : 180))
        if isWaiting { fade(after: 3, thenRest: false) }
    }

    func finish(_ title: String, _ detail: String = "", mood: Mood = .done) {
        isWaiting = false
        let state = Self.state(mood, title, detail, "", nil, .none)
        here = state
        if stays {
            put(state, stale: nil)
        } else if let old = activity {
            activity = nil
            next { await old.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(6))) }
        }
        fade(after: 2.5, thenRest: true)
    }

    func hide() {
        fading?.cancel()
        isWaiting = false
        here = nil
        rest()
    }

    /// Between jobs: a quiet Roamie with a Talk button, there as soon as the person leaves the app. Or nothing, if they prefer.
    func rest() {
        guard stays else {
            guard let old = activity else { return }
            activity = nil
            next { await old.end(nil, dismissalPolicy: .immediate) }
            return
        }
        let cards = Store.shared.state.proposals.count
        put(Self.state(cards == 0 ? .calm : .needsYou, cards == 0 ? "Roamie" : "\(cards) thing\(cards == 1 ? "" : "s") waiting for your tap",
                       cards == 0 ? "Hold, then tap Talk" : "Open Roamie to finish", "", nil, .talk), stale: nil)
    }

    private static func state(_ mood: Mood, _ title: String, _ detail: String, _ short: String, _ progress: Double?,
                              _ buttons: RoamieActivity.Buttons) -> RoamieActivity.ContentState {
        RoamieActivity.ContentState(mood: mood, title: String(title.prefix(80)), detail: String(detail.prefix(140)),
                                    short: String(short.prefix(10)), progress: progress, buttons: buttons)
    }

    private func put(_ state: RoamieActivity.ContentState, stale: Date?) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            problem = "Live Activities are off for Roamie. Turn them on in iOS Settings, Apps, Roamie, Live Activities."
            return
        }
        guard let parts = Bundle.main.builtInPlugInsURL, FileManager.default.fileExists(atPath: parts.appendingPathComponent("RoamieWidgets.appex").path) else {
            problem = "The part that draws in the island is missing. Install Roamie again in Sideloadly, without removing its app extensions."
            return
        }
        let content = ActivityContent(state: state, staleDate: stale)
        if let activity, activity.activityState == .active || activity.activityState == .stale {
            next { await activity.update(content) }
            return
        }
        // iOS may refuse, for example when nothing on screen started it. The work goes on without the island.
        do {
            activity = try Activity.request(attributes: RoamieActivity(), content: content, pushType: nil)
            problem = nil
        } catch { problem = "iOS didn't start it: \(error.localizedDescription)" }
    }

    private func fade(after seconds: Double, thenRest: Bool) {
        fading?.cancel()
        fading = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.here = nil
            guard thenRest else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.rest()
        }
    }

    /// One change at a time, in order.
    private func next(_ change: @escaping () async -> Void) {
        let before = queue
        queue = Task { await before?.value; await change() }
    }
}

/// Inside the app: the island seems to open up and show Roamie. It never takes a tap, so nothing under it is blocked.
struct IslandBubble: View {
    @ObservedObject private var island = Island.shared
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { space in
            let top = space.safeAreaInsets.top
            ZStack(alignment: .top) {
                // Only iPhones with a Dynamic Island have this much room at the top.
                if top >= 51, let state = island.here {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 37) // the real island sits here
                        HStack(spacing: 8) {
                            Buddy(mood: state.mood).frame(width: 30, height: 30)
                            Text(state.title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            sign(state).font(.subheadline.weight(.semibold)).foregroundStyle(Look.glow)
                        }
                        .padding(.horizontal, 16).padding(.bottom, 8)
                    }
                    .frame(width: 216)
                    .background(.black, in: .rect(cornerRadius: 28))
                    .offset(y: -48) // 48 points above the safe area is where the island starts
                    .transition(motion)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity)
            .animation(still ? nil : .spring(duration: 0.4, bounce: 0.25), value: island.here)
        }
        .allowsHitTesting(false)
    }

    private var motion: AnyTransition { still ? .opacity : AnyTransition.scale(scale: 0.4, anchor: .top).combined(with: .opacity) }

    @ViewBuilder private func sign(_ state: RoamieActivity.ContentState) -> some View {
        switch state.mood {
        case .listening: Image(systemName: "waveform").symbolEffect(.variableColor.iterative, isActive: !still)
        case .thinking: if state.short.contains(" of ") { Text(state.short) } else { ProgressView().controlSize(.small).tint(Look.glow) }
        case .done: Image(systemName: "checkmark")
        default: Image(systemName: "ellipsis")
        }
    }
}

/// Asks iOS for a little more time, so a job isn't cut off the moment the person leaves the app.
@MainActor
private final class MoreTime {
    private var id = UIBackgroundTaskIdentifier.invalid
    init() { id = UIApplication.shared.beginBackgroundTask(withName: "Roamie") { [weak self] in MainActor.assumeIsolated { self?.end() } } }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// The job that is running now. One at a time.
@MainActor
final class Work: ObservableObject {
    static let shared = Work()
    @Published private(set) var title: String?
    private var task: Task<Void, Never>?
    private var ticket = UUID()

    var isBusy: Bool { title != nil }

    /// Runs a job that Stop can cancel, and waits for it. A new job stops the one before and starts once it has ended.
    func run<T: Sendable>(_ title: String, _ job: @escaping @MainActor () async -> T) async -> T {
        let before = task
        before?.cancel()
        let mine = UUID()
        ticket = mine
        self.title = title
        Island.shared.show(.thinking, title, short: "Thinking")
        let work = Task { () async -> T in
            await before?.value
            return await job()
        }
        task = Task { await withTaskCancellationHandler { _ = await work.value } onCancel: { work.cancel() } }
        let time = MoreTime()
        let result = await work.value
        time.end()
        if ticket == mine { self.title = nil; task = nil }
        return result
    }

    /// Updates the island while a job runs.
    func step(_ title: String, _ detail: String = "", _ number: Int? = nil, of total: Int? = nil) {
        guard !Task.isCancelled else { return }
        self.title = title
        if let number, let total, total > 0 {
            Island.shared.show(.thinking, title, detail, short: "\(number) of \(total)", progress: Double(number) / Double(total))
        } else {
            Island.shared.show(.thinking, title, detail, short: "Working")
        }
    }

    func stop() async {
        if Listener.shared.listening { Listener.shared.stop(send: false) }
        task?.cancel()
        Island.shared.hide()
    }
}
