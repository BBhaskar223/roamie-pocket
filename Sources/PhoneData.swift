// Reads the parts of the iPhone that iOS lets an app read: calendar, reminders, contacts, steps and device status.
import CallKit
import Contacts
import CoreMotion
import EventKit
import UIKit

@MainActor
final class PhoneData {
    static let shared = PhoneData()
    private let events = EKEventStore()
    private let contacts = CNContactStore()
    private let pedometer = CMPedometer()
    /// Every name in the contacts, for hearing them right. Read once each time Roamie opens; never saved or sent.
    private(set) var names: [String] = []

    func askForAccess() async {
        _ = try? await events.requestFullAccessToEvents()
        _ = try? await events.requestFullAccessToReminders()
        _ = try? await contacts.requestAccess(for: .contacts)
        _ = await steps() // the first read shows the motion prompt
    }

    var calendarAllowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    func agenda(from start: Date, to end: Date) -> [EventLite] {
        guard calendarAllowed else { return [] }
        let match = events.predicateForEvents(withStart: start, end: end, calendars: nil)
        return events.events(matching: match).filter { $0.status != .canceled }.map {
            EventLite(title: $0.title ?? "Untitled", start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay, place: $0.location ?? "")
        }
    }

    func addEvent(title: String, start: Date, minutes: Int) throws {
        let event = EKEvent(eventStore: events)
        event.title = title
        event.startDate = start
        event.endDate = start.addingTimeInterval(Double(minutes) * 60)
        event.calendar = events.defaultCalendarForNewEvents
        try events.save(event, span: .thisEvent)
    }

    /// Open items from Apple's Reminders app due before `end`.
    func appleReminders(before end: Date) async -> [String] {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { return [] }
        let match = events.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)
        return await withCheckedContinuation { (done: CheckedContinuation<[String], Never>) in
            events.fetchReminders(matching: match) { @Sendable found in
                done.resume(returning: (found ?? []).prefix(20).map { $0.title ?? "Untitled" })
            }
        }
    }

    func people(named name: String) -> [Person] {
        guard !name.isEmpty, CNContactStore.authorizationStatus(for: .contacts) != .denied else { return [] }
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactPhoneNumbersKey as CNKeyDescriptor, CNContactNicknameKey as CNKeyDescriptor,
        ]
        let found = (try? contacts.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: name), keysToFetch: keys)) ?? []
        return found.prefix(12).map {
            Person(name: CNContactFormatter.string(from: $0, style: .fullName) ?? name,
                   numbers: $0.phoneNumbers.map { $0.value.stringValue }, nickname: $0.nickname.isEmpty ? nil : $0.nickname)
        }
    }

    var contactsAllowed: Bool { ![.denied, .restricted, .notDetermined].contains(CNContactStore.authorizationStatus(for: .contacts)) }

    func loadNames() async {
        guard contactsAllowed else { return }
        names = await Task.detached(priority: .utility) { () -> [String] in
            var found: [String] = []
            let ask = CNContactFetchRequest(keysToFetch: [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey].map { $0 as CNKeyDescriptor })
            try? CNContactStore().enumerateContacts(with: ask) { person, _ in
                let full = [person.givenName, person.familyName].filter { !$0.isEmpty }.joined(separator: " ")
                for name in [full, person.givenName, person.nickname] where name.count > 1 && found.last != name { found.append(name) }
            }
            return found
        }.value
    }

    /// Contacts for a spoken name: every word for a family member, or the closest name when it was misheard.
    func look(for spoken: String) -> [Person] {
        let found = People.searches(spoken).flatMap { people(named: $0) }
        guard found.isEmpty, !People.isFamily(spoken), let near = Heard.closest(spoken, in: names) else { return found }
        return people(named: near)
    }

    func who(_ spoken: String) -> Who {
        let told = Store.shared.state.settings.whosWho
        if let known = People.keys(spoken).compactMap({ told[$0] }).first { return .one(known) }
        let found = look(for: spoken)
        let answer = People.pick(spoken, from: found)
        // A misheard name is a guess, so it is always asked about.
        if case .one(let person) = answer, !People.isFamily(spoken), !found.contains(where: { Heard.plain($0.name + " " + ($0.nickname ?? "")).contains(People.key(spoken)) }) {
            return .choose([person])
        }
        return answer
    }

    func steps() async -> Int? {
        guard CMPedometer.isStepCountingAvailable() else { return nil }
        let start = Calendar.current.startOfDay(for: Date())
        return await withCheckedContinuation { (done: CheckedContinuation<Int?, Never>) in
            pedometer.queryPedometerData(from: start, to: Date()) { @Sendable data, _ in
                done.resume(returning: data?.numberOfSteps.intValue)
            }
        }
    }

    func status() async -> String {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        var parts: [String] = []
        if device.batteryLevel >= 0 {
            let charging = device.batteryState == .charging || device.batteryState == .full
            parts.append("Battery \(Int((device.batteryLevel * 100).rounded()))%\(charging ? ", charging" : "")")
        }
        parts.append("Low Power Mode \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off")")
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage {
            parts.append("\(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) free")
        }
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical: parts.append("running hot")
        default: break
        }
        parts.append("iOS \(device.systemVersion)")
        if let steps = await steps() { parts.append("\(steps) steps today") }
        return parts.joined(separator: ", ")
    }
}

/// iOS hides who called and the call history. While Roamie is running it can notice an unanswered incoming call.
@MainActor
final class CallWatcher: NSObject, CXCallObserverDelegate {
    static let shared = CallWatcher()
    private let observer = CXCallObserver()

    func start() { observer.setDelegate(self, queue: .main) }

    nonisolated func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        guard call.hasEnded, !call.hasConnected, !call.isOutgoing else { return }
        Task { @MainActor in
            _ = Store.shared.addToInbox(app: "Phone", title: "Missed call", message: "iOS doesn't tell apps who called. Check Recents.")
        }
    }
}
