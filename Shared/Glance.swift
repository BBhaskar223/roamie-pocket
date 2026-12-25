// The little that the widgets and the Dynamic Island may know. The inbox, chat and memory are never written here.
import ActivityKit
import Foundation

/// The Dynamic Island and its Lock Screen version.
struct RoamieActivity: ActivityAttributes {
    enum Buttons: String, Codable, Hashable { case none, stop, listening, review, order, talk }

    struct ContentState: Codable, Hashable {
        var mood: Mood
        var title: String
        var detail: String
        /// The few letters beside the camera: "2 of 3" or "₹223".
        var short: String
        /// How far through real steps, 0 to 1. nil when there are none to count.
        var progress: Double?
        var buttons: Buttons
    }
}

struct Glance: Codable, Equatable {
    struct Moment: Codable, Equatable {
        var from: Date
        var title: String
        var detail: String
    }
    struct Todo: Codable, Equatable, Identifiable {
        var id: UUID
        var text: String
    }
    var moments: [Moment] = []
    var todos: [Todo] = []
    var needsYou = false
    var madeAt = Date()

    /// What to show at a given time. Old news is dropped instead of being shown as if it were current.
    func now(_ date: Date) -> Moment? {
        guard date.timeIntervalSince(madeAt) < 36 * 3600 else { return nil }
        return moments.last { $0.from <= date }
    }

    /// Each event stays up until it starts, then the next one takes over.
    static func moments(_ events: [(title: String, start: Date, detail: String)], now: Date) -> [Moment] {
        let coming = events.filter { $0.start > now }.sorted { $0.start < $1.start }.prefix(12)
        var out: [Moment] = []
        var from = now
        for event in coming {
            if out.last?.from == from { continue } // two things at the same minute: the first is enough
            out.append(Moment(from: from, title: event.title, detail: event.detail))
            from = event.start
        }
        out.append(Moment(from: from, title: "Nothing coming up", detail: "Tap to ask me something"))
        return out
    }
}

/// The small space the app and widgets share. Sideloading tools may rename it, so a few likely names are tried.
/// Without it the app still works, and the widgets just offer Ask and Talk.
enum SharedBox {
    static let group = "group.com.example.roamiepocket"

    static let defaults: UserDefaults? = {
        var names = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
        names.append(group)
        var bundle = Bundle.main.bundleIdentifier ?? ""
        if bundle.hasSuffix(".widgets") { bundle = String(bundle.dropLast(8)) }
        names.append("group." + bundle)
        if let team = bundle.split(separator: ".").last, bundle.hasPrefix("com.example.roamiepocket.") { names.append(group + "." + team) }
        let name = names.first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
        return name.flatMap { UserDefaults(suiteName: $0) }
    }()

    static func read() -> Glance? {
        defaults?.data(forKey: "glance").flatMap { try? JSONDecoder().decode(Glance.self, from: $0) }
    }

    static func write(_ glance: Glance) {
        guard let data = try? JSONEncoder().encode(glance) else { return }
        defaults?.set(data, forKey: "glance")
    }
}
