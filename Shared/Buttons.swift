// What the buttons in the widgets, Control Center and the Dynamic Island do. Both the app and the widgets need these
// types, but the work always happens in the app: iOS runs a LiveActivityIntent there, not in the widget.
import AppIntents
import Foundation

struct TalkIntent: AppIntent {
    static var title: LocalizedStringResource = "Talk to Roamie"
    static var description = IntentDescription("Opens Roamie and starts listening.")
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if ROAMIE_APP
        Router.shared.talk()
        #endif
        return .result()
    }
}

struct OpenBasketIntent: AppIntent {
    static var title: LocalizedStringResource = "Review My Basket"
    static var openAppWhenRun = true
    static var isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if ROAMIE_APP
        Router.shared.open(.basket)
        #endif
        return .result()
    }
}

struct OpenChatIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Roamie's Chat"
    static var openAppWhenRun = true
    static var isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if ROAMIE_APP
        Router.shared.open(.chat)
        #endif
        return .result()
    }
}

struct StopIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop Roamie"
    static var description = IntentDescription("Stops whatever Roamie is working on.")

    @MainActor
    func perform() async throws -> some IntentResult {
        #if ROAMIE_APP
        await Work.shared.stop()
        #endif
        return .result()
    }
}

struct FinishTalkingIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Finish Talking"
    static var isDiscoverable = false

    @MainActor
    func perform() async throws -> some IntentResult {
        #if ROAMIE_APP
        Listener.shared.stop(send: true)
        #endif
        return .result()
    }
}

struct FinishReminderIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Finish a Reminder"
    static var isDiscoverable = false

    @Parameter(title: "Reminder")
    var item: String

    init() {}
    init(_ id: UUID) { item = id.uuidString }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if ROAMIE_APP
        if let id = UUID(uuidString: item) {
            Store.shared.complete(id)
            await Planner.rebuild()
        }
        #endif
        return .result()
    }
}

/// Buys exactly the basket that was shown, and only on an unlocked iPhone. If anything changed, nothing is bought.
struct PlaceOrderIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Place This Order"
    static var isDiscoverable = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        #if ROAMIE_APP
        await Shopper.shared.placeOrder()
        #endif
        return .result()
    }
}
