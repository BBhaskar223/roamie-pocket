// Notifications. iOS doesn't let an app run all day, so everything known ahead of time is scheduled ahead of time,
// and the plan is rebuilt whenever the app, a shortcut or a background refresh runs.
import BackgroundTasks
import Foundation
import UserNotifications
import WidgetKit

@MainActor
enum Planner {
    static let refreshID = "roamie.refresh"
    private static let center = UNUserNotificationCenter.current()

    private static let delegate = NotificationDelegate() // the center only keeps a weak link to it

    static func setUp() {
        center.delegate = delegate
        let done = UNNotificationAction(identifier: "done", title: "Done")
        let snooze = UNNotificationAction(identifier: "snooze", title: "Snooze 10 minutes")
        let tomorrow = UNNotificationAction(identifier: "tomorrow", title: "Tomorrow")
        let handled = UNNotificationAction(identifier: "handled", title: "Handled")
        let later = UNNotificationAction(identifier: "later", title: "Remind me in an hour")
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "commitment", actions: [done, snooze, tomorrow], intentIdentifiers: []),
            UNNotificationCategory(identifier: "message", actions: [handled, later], intentIdentifiers: []),
        ])
    }

    static func askForNotifications() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    static func canNotify() async -> Bool {
        let status = await center.notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }

    static func scheduleBackgroundRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        request.earliestBeginDate = Date().addingTimeInterval(45 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    static func notifyNow(_ item: InboxItem) async {
        await add(id: "message.\(item.id.uuidString)", title: "\(item.app): \(item.title)",
                  body: item.message.isEmpty ? "Needs you." : String(item.message.prefix(180)), at: nil,
                  category: "message", item: item.id)
    }

    static func rebuild() async {
        let store = Store.shared
        guard !store.readOnly else { return }
        let settings = store.state.settings
        let calendar = Calendar.current
        let now = Date()
        let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("plan.") }
        center.removePendingNotificationRequests(withIdentifiers: old)

        // iOS keeps at most 64 pending notifications per app: 40 commitments, 14 events, 6 briefings.
        var budget = 40
        for item in store.openCommitments {
            guard budget > 0, let due = item.due else { continue }
            var times = [due]
            if let rule = item.repeats {
                // The next few are scheduled too, so an ignored nudge doesn't end the series.
                var last = max(due, now) // skips the times that already went by
                for _ in 0..<3 { last = rule.next(from: item.seriesStart ?? due, after: last); times.append(last) }
            }
            for time in times where time > now && budget > 0 {
                await add(id: "plan.commitment.\(item.id.uuidString).\(Int(time.timeIntervalSince1970))", title: "Reminder",
                          body: item.text, at: time, category: "commitment", item: item.id)
                budget -= 1
            }
        }

        if settings.headsUpMinutes > 0 {
            let soon = PhoneData.shared.agenda(from: now, to: now.addingTimeInterval(2 * 86400)).filter { !$0.allDay && $0.start > now }
            for (index, event) in soon.prefix(14).enumerated() {
                let time = event.start.addingTimeInterval(-Double(settings.headsUpMinutes) * 60)
                guard time > now else { continue }
                await add(id: "plan.event.\(index)", title: "\(event.title) at \(Brief.time(event.start))",
                          body: event.place.isEmpty ? "Starts in \(settings.headsUpMinutes) minutes." : event.place, at: time)
            }
        }

        for offset in 0..<3 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)),
                  let next = calendar.date(byAdding: .day, value: 1, to: day) else { continue }
            if settings.briefOn, let time = calendar.date(bySettingHour: settings.briefHour, minute: 0, second: 0, of: day), time > now {
                await add(id: "plan.brief.\(offset)", title: settings.name.isEmpty ? "Good morning" : "Good morning, \(settings.name)",
                          body: await briefText(from: day, to: next, steps: false), at: time)
            }
            if settings.wrapOn, let time = calendar.date(bySettingHour: settings.wrapHour, minute: 0, second: 0, of: day), time > now,
               let after = calendar.date(byAdding: .day, value: 1, to: next) {
                await add(id: "plan.wrap.\(offset)", title: "Tomorrow", body: await briefText(from: next, to: after, steps: false), at: time)
            }
        }
        try? await center.setBadgeCount(store.waiting.count)
        store.lookBack(now: now)
        updateWidgets(now: now)
    }

    /// Hands the widgets the next few events and reminders, and nothing else.
    private static func updateWidgets(now: Date) {
        let store = Store.shared
        let events = PhoneData.shared.agenda(from: now, to: now.addingTimeInterval(36 * 3600)).filter { !$0.allDay }.map { event in
            (title: "\(event.title) at \(Brief.time(event.start))", start: event.start, detail: event.place.isEmpty ? "On your calendar" : event.place)
        }
        let due = store.openCommitments.compactMap { item in
            item.due.map { (title: item.text, start: $0, detail: "At \(Brief.time($0))") }
        }.filter { $0.start < now.addingTimeInterval(36 * 3600) }
        var glance = Glance(moments: Glance.moments(events + due, now: now),
                            todos: store.openCommitments.prefix(3).map { Glance.Todo(id: $0.id, text: String($0.text.prefix(80))) },
                            needsYou: !store.state.proposals.isEmpty || store.state.basket != nil)
        glance.madeAt = now
        SharedBox.write(glance)
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func briefText(from start: Date, to end: Date, steps: Bool) async -> String {
        let store = Store.shared
        let own = store.openCommitments.filter { ($0.due ?? .distantFuture) < end }.map(\.text)
        let apple = await PhoneData.shared.appleReminders(before: end)
        var walked: Int?
        if steps { walked = await PhoneData.shared.steps() }
        return Brief.text(events: PhoneData.shared.agenda(from: start, to: end), due: own + apple.filter { !own.contains($0) },
                          waiting: store.waiting.count, steps: walked)
    }

    static func today() async -> String {
        let start = Calendar.current.startOfDay(for: Date())
        return await briefText(from: start, to: start.addingTimeInterval(86400), steps: true)
    }

    private static func add(id: String, title: String, body: String, at date: Date?, category: String = "",
                            item: UUID? = nil) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = category
        if let item { content.userInfo = ["item": item.uuidString] }
        var trigger: UNNotificationTrigger?
        if let date {
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        }
        try? await center.add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    static func handle(action: String, item: UUID) async {
        let store = Store.shared
        switch action {
        case "done": store.complete(item)
        case "snooze": store.move(item, to: Date().addingTimeInterval(600))
        case "tomorrow": store.move(item, to: Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date().addingTimeInterval(86400))
        case "handled": store.setHandled(item)
        case "later":
            if let message = store.state.inbox.first(where: { $0.id == item }) {
                store.addCommitment("Reply to \(message.title) (\(message.app))", due: Date().addingTimeInterval(3600))
            }
        default: return
        }
        await rebuild()
    }
}

@MainActor
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let text = response.notification.request.content.userInfo["item"] as? String, let item = UUID(uuidString: text) else { return }
        await Planner.handle(action: response.actionIdentifier, item: item)
    }
}
