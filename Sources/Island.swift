// Shows what Roamie is really doing in the Dynamic Island, and keeps track of the job so Stop can stop it.
import ActivityKit
import Foundation

@MainActor
final class Island {
    static let shared = Island()
    private var activity: Activity<RoamieActivity>?
    private var queue: Task<Void, Never>?
    /// Showing something that waits for a tap, so an ordinary "Done" shouldn't replace it.
    private(set) var isWaiting = false

    /// Anything left over from a run that iOS ended is no longer true.
    func clearOld() {
        for old in Activity<RoamieActivity>.activities where old.id != activity?.id {
            Task { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func show(_ mood: Mood, _ title: String, _ detail: String = "", short: String = "", progress: Double? = nil,
              buttons: RoamieActivity.Buttons = .stop) {
        isWaiting = buttons == .review || buttons == .order
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let state = RoamieActivity.ContentState(mood: mood, title: String(title.prefix(80)), detail: String(detail.prefix(140)),
                                                short: String(short.prefix(10)), progress: progress, buttons: buttons)
        // Marked as out of date if nothing updates it, so it never keeps claiming to be busy.
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(buttons == .order ? 900 : 180))
        if let activity, activity.activityState == .active || activity.activityState == .stale {
            next { await activity.update(content) }
        } else {
            // iOS may refuse, for example when nothing on screen started it. The work goes on without the island.
            activity = try? Activity.request(attributes: RoamieActivity(), content: content, pushType: nil)
        }
    }

    func finish(_ title: String, _ detail: String = "", mood: Mood = .done) {
        isWaiting = false
        guard let old = activity else { return }
        activity = nil
        let state = RoamieActivity.ContentState(mood: mood, title: String(title.prefix(80)), detail: String(detail.prefix(140)),
                                                short: "", progress: nil, buttons: .none)
        next { await old.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(6))) }
    }

    func hide() {
        isWaiting = false
        guard let old = activity else { return }
        activity = nil
        next { await old.end(nil, dismissalPolicy: .immediate) }
    }

    /// One change at a time, in order.
    private func next(_ change: @escaping () async -> Void) {
        let before = queue
        queue = Task { await before?.value; await change() }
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
        let result = await work.value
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
