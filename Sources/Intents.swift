// What Siri, Shortcuts, the Action button and automations can ask Roamie to do.
import AppIntents
import Foundation

/// A LiveActivityIntent, so iOS lets it show in the Dynamic Island when Siri starts it.
struct AskRoamieIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Ask Roamie"
    static var description = IntentDescription("Ask about your day, save a reminder, or prepare a message.")

    @Parameter(title: "Question", requestValueDialog: "What do you need?")
    var question: String

    @Parameter(title: "Who answers", default: .usual)
    var who: SiriBrain

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let answer = await Brain.ask(question, using: who.choice)
        return .result(value: answer, dialog: "\(answer)")
    }
}

/// Lets someone say "Ask Roamie with Gemini" for one question without changing Settings.
enum SiriBrain: String, AppEnum {
    case usual, apple, claude, chatGPT, gemini

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "AI"
    static var caseDisplayRepresentations: [SiriBrain: DisplayRepresentation] = [
        .usual: "My usual AI", .apple: "Apple's AI", .claude: "Claude", .chatGPT: "ChatGPT", .gemini: "Gemini",
    ]

    @MainActor
    var choice: BrainChoice? {
        switch self {
        case .usual: return nil
        case .apple: return .apple
        case .claude: return .claude
        case .gemini: return .gemini
        case .chatGPT:
            ChatGPTAccount.shared.load()
            return !CloudBrain.isConnected(.chatGPT) && CloudBrain.isConnected(.openAI) ? .openAI : .chatGPT
        }
    }
}

/// Used by the iOS 27 "Notification" automation: this is how WhatsApp and other apps reach Roamie.
struct LogNotificationIntent: AppIntent {
    static var title: LocalizedStringResource = "Give Roamie a Notification"
    static var description = IntentDescription("Saves a notification to Roamie's inbox on this iPhone and alerts you if it matters. One-time codes are ignored.")

    @Parameter(title: "App", default: "WhatsApp")
    var app: String

    @Parameter(title: "From")
    var sender: String?

    @Parameter(title: "Message")
    var message: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        if let item = Store.shared.addToInbox(app: app, title: sender ?? "", message: message ?? "") {
            Store.shared.notice(.notifications, "\(item.app) from \(item.title.isEmpty ? "someone" : item.title)")
            if item.urgency == .high { await Planner.notifyNow(item) }
            await Planner.rebuild()
        }
        return .result()
    }
}

struct ReadScreenshotIntent: AppIntent {
    static var title: LocalizedStringResource = "Show Roamie a Screenshot"
    static var description = IntentDescription("Reads the text in a screenshot on this iPhone and answers about it.")

    @Parameter(title: "Screenshot")
    var image: IntentFile

    @Parameter(title: "Question")
    var question: String?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = try await ScreenReader.text(in: image.data)
        guard !text.isEmpty else {
            let sorry = "I couldn't find any words in that picture."
            return .result(value: sorry, dialog: "\(sorry)")
        }
        Store.shared.notice(.screen, "Showed me a screen")
        let asked = question ?? ""
        let answer = await Brain.ask(asked.isEmpty ? "What matters here, and what should I do next?" : asked, untrusted: text)
        return .result(value: answer, dialog: "\(answer)")
    }
}

enum PageWish: String, AppEnum {
    case summary, pdf, note
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "What to make"
    static var caseDisplayRepresentations: [PageWish: DisplayRepresentation] = [
        .summary: "Just tell me", .pdf: "Save a PDF", .note: "Save a note",
    ]
    var kind: DocKind? {
        switch self {
        case .summary: return nil
        case .pdf: return .pdf
        case .note: return .note
        }
    }
}

/// Put this in a shortcut that shows in the Share Sheet: any page, PDF, picture or text file can then be shared to Roamie.
struct GivePageIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Give Roamie a Page or File"
    static var description = IntentDescription("Summarises a web page, PDF, picture or text file, and can save the summary as a PDF.")

    @Parameter(title: "Web page")
    var page: URL?

    @Parameter(title: "File")
    var file: IntentFile?

    @Parameter(title: "Make", default: .summary)
    var make: PageWish

    @Parameter(title: "Question")
    var question: String?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let asked = (question ?? "").isEmpty ? "Summarise this" : question ?? ""
        let reply: String
        if let page {
            reply = await Brain.digest(asked, save: make.kind) { try await PageReader.read(page) }
        } else if let file {
            reply = await Brain.digest("\(asked) (\(file.filename))", save: make.kind) { try await PageReader.read(file.data, name: file.filename) }
        } else {
            reply = "Share a web page or a file with me."
        }
        return .result(value: reply, dialog: "\(reply)")
    }
}

/// For the missed-call automation. Answers with the person's own message, or with No. Plain rules decide, never an AI.
struct ShouldReplyIntent: AppIntent {
    static var title: LocalizedStringResource = "Should Roamie Reply?"
    static var description = IntentDescription("Gives your busy message after a missed call from someone on your list, or the word No.")

    @Parameter(title: "From")
    var sender: String?

    @Parameter(title: "Message")
    var message: String?

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let store = Store.shared
        if store.readOnly { store.reload() }
        let title = sender ?? "", text = message ?? ""
        guard !store.readOnly, let name = Busy.whom(store.state.busy, title: title, message: text) else {
            if !store.readOnly, store.state.busy.isOn(), let caller = Busy.caller(title: title, message: text) {
                store.state.busy.log = Array((store.state.busy.log + [BusyReply(name: caller, replied: false)]).suffix(100))
            }
            return .result(value: "No")
        }
        // Noted before it is sent, so two notifications for one call can't both get a reply.
        store.state.busy.log = Array((store.state.busy.log + [BusyReply(name: name, replied: true)]).suffix(100))
        return .result(value: store.state.busy.message)
    }
}

enum DoingWhat: String, AppEnum {
    case opened, closed, other
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "What happened"
    static var caseDisplayRepresentations: [DoingWhat: DisplayRepresentation] = [.opened: "Opened an app", .closed: "Closed an app", .other: "Something else"]
}

/// Called by the person's own automations. Does nothing unless they switched this on under Noticing.
struct TellRoamieIntent: AppIntent {
    static var title: LocalizedStringResource = "Tell Roamie What I'm Doing"
    static var description = IntentDescription("Notes an app you opened, or something like charging or an alarm. Kept on this iPhone for 7 days.")

    @Parameter(title: "What", default: .opened)
    var what: DoingWhat

    @Parameter(title: "App or event")
    var name: String

    @MainActor
    func perform() async throws -> some IntentResult {
        switch what {
        case .opened: Store.shared.notice(.apps, "Opened " + name)
        case .closed: Store.shared.notice(.apps, "Closed " + name)
        case .other: Store.shared.notice(.day, name)
        }
        return .result()
    }
}

/// For the "Roamie Control" shortcut and Siri: a checked command, or No.
struct SettingIntent: AppIntent {
    static var title: LocalizedStringResource = "Check a Phone Setting Command"
    static var description = IntentDescription("Turns a request such as Low Power Mode, on into a command your Roamie Control shortcut can run. Anything not on the list gives No.")

    @Parameter(title: "Setting")
    var setting: String

    @Parameter(title: "Value")
    var value: String

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: PhoneControl.command(setting, value) ?? "No")
    }
}

struct BriefingIntent: AppIntent {
    static var title: LocalizedStringResource = "Roamie's Briefing"
    static var description = IntentDescription("Your calendar, reminders and waiting messages for today.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let brief = await Planner.today()
        await Planner.rebuild()
        return .result(value: brief, dialog: "\(brief)")
    }
}

struct AddReminderIntent: AppIntent {
    static var title: LocalizedStringResource = "Add a Roamie Reminder"
    static var description = IntentDescription("Saves a reminder. Works without any AI model.")

    @Parameter(title: "Reminder", requestValueDialog: "What should I remind you about?")
    var text: String

    @Parameter(title: "When", requestValueDialog: "When?")
    var when: Date

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        Store.shared.addCommitment(text, due: when)
        await Planner.rebuild()
        return .result(dialog: "I'll remind you \(Toolkit.stamp(when)).")
    }
}

struct RoamieShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskRoamieIntent(), phrases: ["Ask \(.applicationName)", "Talk to \(.applicationName)", "Ask \(.applicationName) with \(\.$who)"],
                    shortTitle: "Ask", systemImageName: "bubble.left.fill")
        AppShortcut(intent: BriefingIntent(), phrases: ["\(.applicationName) briefing", "Brief me with \(.applicationName)"],
                    shortTitle: "Briefing", systemImageName: "sun.max.fill")
        AppShortcut(intent: AddReminderIntent(), phrases: ["Add a \(.applicationName) reminder"],
                    shortTitle: "Reminder", systemImageName: "bell.fill")
        AppShortcut(intent: TalkIntent(), phrases: ["Open \(.applicationName) and listen"],
                    shortTitle: "Talk", systemImageName: "mic.fill")
        AppShortcut(intent: StopIntent(), phrases: ["Stop \(.applicationName)"],
                    shortTitle: "Stop", systemImageName: "stop.fill")
    }
}
