// Pure rules with no phone access, so every one is covered by Tests/LogicTests.swift.
import Foundation

// MARK: - Times

enum When {
    /// Reads "in 10m", "in 1h 30m", "2026-12-31 09:00", "2026-12-31", or plain words like "tomorrow at 3pm".
    static func parse(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        if let seconds = relative(text) { return now.addingTimeInterval(seconds) }
        if let date = local(text, calendar: calendar) { return date }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        return detector.firstMatch(in: text, options: [], range: range)?.date
    }

    /// "2026-12-25 14:05 Friday", in the iPhone's own time zone: the same layout the tools accept.
    static func stamp(_ date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm EEEE"
        return formatter.string(from: date)
    }

    private static func relative(_ text: String) -> TimeInterval? {
        let body = text.hasPrefix("in ") ? String(text.dropFirst(3)) : text
        let units: [String: Double] = [
            "s": 1, "sec": 1, "secs": 1, "second": 1, "seconds": 1,
            "m": 60, "min": 60, "mins": 60, "minute": 60, "minutes": 60,
            "h": 3600, "hr": 3600, "hrs": 3600, "hour": 3600, "hours": 3600,
            "d": 86400, "day": 86400, "days": 86400, "w": 604800, "week": 604800, "weeks": 604800,
        ]
        guard let regex = try? NSRegularExpression(pattern: "(\\d+(?:\\.\\d+)?)\\s*([a-z]+)") else { return nil }
        let ns = body as NSString
        let matches = regex.matches(in: body, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }
        var total = 0.0
        var rest = body
        for match in matches {
            guard let amount = Double(ns.substring(with: match.range(at: 1))),
                  let unit = units[ns.substring(with: match.range(at: 2))] else { return nil }
            total += amount * unit
            rest = rest.replacingOccurrences(of: ns.substring(with: match.range), with: "")
        }
        // Anything left over means this was not purely a duration ("3 days after christmas").
        let leftover = rest.replacingOccurrences(of: "and", with: "").trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        return leftover.isEmpty && total > 0 ? total : nil
    }

    private static func local(_ text: String, calendar: Calendar) -> Date? {
        let clean = text.replacingOccurrences(of: "t", with: " ")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
        formatter.isLenient = false
        for format in ["yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: clean) { return date }
        }
        formatter.dateFormat = "yyyy-MM-dd"
        guard let day = formatter.date(from: clean) else { return nil }
        return calendar.date(bySettingHour: 10, minute: 0, second: 0, of: day)
    }
}

enum Repeat: String, Codable, CaseIterable {
    case daily, weekdays, weekly, monthly

    static func parse(_ raw: String) -> Repeat? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch text {
        case "every day", "each day": return .daily
        case "every weekday": return .weekdays
        case "every week": return .weekly
        case "every month": return .monthly
        default: return Repeat(rawValue: text)
        }
    }

    /// The first time after `now` in the series that began at `start`. Keeps the wall-clock time across clock changes.
    func next(from start: Date, after now: Date, calendar: Calendar = .current) -> Date {
        var step = 0
        while step < 4000 {
            let date: Date?
            switch self {
            case .daily, .weekdays: date = calendar.date(byAdding: .day, value: step, to: start)
            case .weekly: date = calendar.date(byAdding: .day, value: step * 7, to: start)
            case .monthly: date = calendar.date(byAdding: .month, value: step, to: start)
            }
            guard let date else { break }
            if date > now && (self != .weekdays || !calendar.isDateInWeekend(date)) { return date }
            step += 1
        }
        return now.addingTimeInterval(86400)
    }
}

// MARK: - Messages

enum Urgency: String, Codable { case low, normal, high }

struct Verdict: Equatable {
    var urgency: Urgency
    var needsReply: Bool
}

enum Triage {
    /// One-time codes and password messages are never stored, shown to a model or repeated in a notification.
    static func isSecret(_ text: String) -> Bool {
        let words = "(?i)\\b(code|otp|passcode|password|pin|2fa|verification|verify|one[- ]time)\\b"
        let digits = "(?<!\\d)\\d{3}[- ]?\\d{1,5}(?!\\d)"
        let has: (String) -> Bool = { text.range(of: $0, options: .regularExpression) != nil }
        return (has(words) && has(digits)) || has("(?i)\\b(your|the) (temporary )?password is\\b") || hasCard(text)
    }

    /// For long text, where a page may well have the word "code" and a number: hides only what is clearly a secret.
    static func hidingSecrets(_ text: String) -> String {
        var out = text
        for pattern in ["(?i)(?<=\\b(verification code|security code|login code|otp|pin|passcode|password)( is|:)\\s)\\S*\\d\\S*", "(?i)\\b\\d{4,8}(?= is your\\b)"] {
            out = out.replacingOccurrences(of: pattern, with: "[hidden]", options: .regularExpression)
        }
        guard hasCard(out) else { return out }
        return out.replacingOccurrences(of: "(?<!\\d)\\d(?:[ -]?\\d){12,18}(?!\\d)", with: "[hidden]", options: .regularExpression)
    }

    /// A payment card number: 13 to 19 digits that pass the checksum every card uses.
    static func hasCard(_ text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: "(?<!\\d)\\d(?:[ -]?\\d){12,18}(?!\\d)") else { return false }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).contains { match in
            let digits = ns.substring(with: match.range).compactMap(\.wholeNumberValue)
            let sum = digits.reversed().enumerated().reduce(0) { total, pair in
                let value = pair.offset % 2 == 1 ? pair.element * 2 : pair.element
                return total + (value > 9 ? value - 9 : value)
            }
            return sum % 10 == 0 && Set(digits).count > 1
        }
    }

    static func judge(app: String, title: String, message: String, people: [String]) -> Verdict {
        let text = "\(title) \(message)".lowercased()
        let sender = title.lowercased()
        let important = people.contains { !$0.isEmpty && sender.contains($0.lowercased()) }
        let missed = text.contains("missed") && text.contains("call")
        let has: (String) -> Bool = { text.range(of: $0, options: .regularExpression) != nil }
        let urgent = has("\\b(urgent|emergency|asap|right now|call me|hospital|immediately|accident|last chance to reply)\\b")
        let promo = has("\\b(% off|sale|discount|unsubscribe|newsletter|promo|voucher|deal of the day)\\b") || has("\\d+% off")
        let asks = message.contains("?") || has("\\b(can you|could you|let me know|please (send|call|reply|confirm)|are you)\\b")
        if promo && !important { return Verdict(urgency: .low, needsReply: false) }
        return Verdict(urgency: urgent || missed || important ? .high : .normal, needsReply: missed || asks)
    }
}

struct ChatLine: Equatable {
    var time: String
    var sender: String
    var text: String
}

enum WhatsAppExport {
    /// Reads the _chat.txt that WhatsApp's "Export Chat" makes, in its iPhone and Android layouts.
    static func parse(_ file: String) -> [ChatLine] {
        let hidden = CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202C}\u{FEFF}")
        let clean = String(String.UnicodeScalarView(file.unicodeScalars.filter { !hidden.contains($0) }))
        let stamp = "\\d{1,4}[/.-]\\d{1,2}[/.-]\\d{1,4},? \\d{1,2}[:.]\\d{2}(?:[:.]\\d{2})?(?:\\s?[AaPp]\\.?[Mm]\\.?)?"
        guard let regex = try? NSRegularExpression(pattern: "^(?:\\[(\(stamp))\\]|(\(stamp)) -) ([^:]{1,80}): (.*)$") else { return [] }
        var lines: [ChatLine] = []
        for line in clean.components(separatedBy: .newlines) {
            let ns = line as NSString
            if let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                let at = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
                lines.append(ChatLine(time: ns.substring(with: at), sender: ns.substring(with: match.range(at: 3)),
                                      text: ns.substring(with: match.range(at: 4))))
            } else if !lines.isEmpty, !line.isEmpty, line.range(of: "^(\\[)?\(stamp)", options: .regularExpression) == nil {
                lines[lines.count - 1].text += "\n" + line
            }
        }
        return lines
    }
}

// MARK: - Links that open another app with a draft (the person still presses Send or Call)

enum Draft {
    static func dialCode(region: String) -> String {
        ["IN": "91", "US": "1", "CA": "1", "GB": "44", "AU": "61", "NZ": "64", "AE": "971", "SG": "65", "MY": "60", "SA": "966", "QA": "974",
         "PK": "92", "BD": "880", "LK": "94", "NP": "977", "ZA": "27", "IE": "353", "DE": "49", "FR": "33"][region] ?? ""
    }

    /// Digits with the country code, which wa.me needs. nil when the number has none and none is known.
    static func international(_ number: String, countryCode: String) -> String? {
        let digits = number.filter { ("0"..."9").contains($0) }
        guard digits.count >= 6 else { return nil }
        if number.trimmingCharacters(in: .whitespaces).hasPrefix("+") { return digits }
        if digits.hasPrefix("00") { return String(digits.dropFirst(2)) }
        let code = countryCode.filter { ("0"..."9").contains($0) }
        guard !code.isEmpty else { return nil }
        return code + (digits.hasPrefix("0") ? String(digits.dropFirst()) : digits)
    }

    private static func encode(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    static func whatsApp(number: String?, text: String, countryCode: String) -> URL? {
        if let number, let full = international(number, countryCode: countryCode) {
            return URL(string: "https://wa.me/\(full)?text=\(encode(text))")
        }
        return URL(string: "whatsapp://send?text=\(encode(text))") // WhatsApp asks which chat
    }

    static func sms(number: String, text: String) -> URL? {
        URL(string: "sms:\(dial(number))&body=\(encode(text))")
    }

    static func call(number: String) -> URL? {
        let clean = dial(number)
        return clean.isEmpty ? nil : URL(string: "tel:\(clean)")
    }

    private static func dial(_ number: String) -> String {
        String(number.filter { ("0"..."9").contains($0) || $0 == "+" })
    }
}

// MARK: - Briefings

struct EventLite: Equatable {
    var title: String
    var start: Date
    var end: Date
    var allDay: Bool
    var place: String
}

enum Brief {
    static func clashes(_ events: [EventLite]) -> [(EventLite, EventLite)] {
        let timed = events.filter { !$0.allDay }.sorted { $0.start < $1.start }
        var found: [(EventLite, EventLite)] = []
        for (index, first) in timed.enumerated() {
            for second in timed.dropFirst(index + 1) where second.start < first.end { found.append((first, second)) }
        }
        return found
    }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    static func text(events: [EventLite], due: [String], waiting: Int, steps: Int? = nil) -> String {
        var parts: [String] = []
        let timed = events.filter { !$0.allDay }.sorted { $0.start < $1.start }
        if let first = timed.first {
            parts.append(timed.count == 1 ? "One event: \(first.title) at \(time(first.start))."
                                          : "\(timed.count) events, starting with \(first.title) at \(time(first.start)).")
        } else {
            parts.append("Nothing timed on your calendar.")
        }
        let whole = events.filter(\.allDay).map(\.title)
        if !whole.isEmpty { parts.append("All day: \(whole.prefix(2).joined(separator: ", ")).") }
        if let clash = clashes(events).first { parts.append("Heads up: \(clash.0.title) overlaps \(clash.1.title).") }
        if !due.isEmpty { parts.append("Due: \(due.prefix(3).joined(separator: "; "))\(due.count > 3 ? " and \(due.count - 3) more" : "").") }
        if waiting > 0 { parts.append("\(waiting) message\(waiting == 1 ? "" : "s") waiting for a reply.") }
        if let steps, steps > 0 { parts.append("\(steps.formatted()) steps so far.") }
        return parts.joined(separator: " ")
    }
}

/// The online AIs a person can connect with their own account.
enum Provider: String, Codable, CaseIterable, Identifiable {
    case claude, chatGPT, openAI, gemini
    var id: String { rawValue }
    var label: String {
        switch self {
        case .claude: return "Claude"
        case .chatGPT: return "ChatGPT"
        case .openAI: return "OpenAI"
        case .gemini: return "Gemini"
        }
    }
    var defaultModel: String {
        switch self {
        case .claude: return "claude-opus-5-6"
        case .chatGPT, .openAI: return "gpt-6.2-sol"
        case .gemini: return "gemini-helium"
        }
    }
}

/// Who the person wants to answer.
enum BrainChoice: String, Codable, CaseIterable, Identifiable {
    case apple, auto, claude, chatGPT, openAI, gemini
    var id: String { rawValue }
    var provider: Provider? { Provider(rawValue: rawValue) }
    var label: String {
        switch self {
        case .apple: return "Apple's AI, on this iPhone"
        case .auto: return "Auto"
        case .claude: return "Claude"
        case .chatGPT: return "ChatGPT (your plan)"
        case .openAI: return "OpenAI (API key)"
        case .gemini: return "Gemini"
        }
    }
}

enum Answerer: Equatable {
    case apple, online(Provider)
    var label: String {
        switch self {
        case .apple: return "Apple's AI"
        case .online(let provider): return provider.label
        }
    }
}

// MARK: - Which AI and which tools a request needs

enum Route {
    /// Who to try, in order. Never falls over to an online AI that wasn't chosen.
    static func order(_ choice: BrainChoice, online: Provider, onlineOK: Bool, localOK: Bool, isHeavy: Bool) -> [Answerer] {
        var order: [Answerer] = localOK ? [.apple] : []
        guard choice != .apple, onlineOK else { return order }
        order.insert(.online(online), at: choice.provider != nil || isHeavy ? 0 : order.count)
        return order
    }

    static func isPrivate(_ text: String) -> Bool {
        matches(text, "\\b(messages?|whatsapp|texts?|inbox|repl(y|ies)|said|contacts?|calls?|notifications?)\\b")
    }

    /// Filling a basket is only offered when asked for, and never in the same request as a web search.
    static func fillsBasket(_ text: String) -> Bool {
        matches(text, "\\b(basket|cart|grocer(y|ies)|instamart|order|restock)\\b")
    }

    static func isHeavy(_ text: String) -> Bool {
        text.count > 500 || matches(text, "\\b(research|look up|search|news|latest|price|compare|essay|write (me )?(a|an) (long|full)|plan (a|my) (trip|week|project))\\b")
    }

    /// The small on-device model does better with a few tools than with all of them. No clear topic: it gets the everyday ones.
    static func groups(_ text: String) -> Set<ToolGroup> {
        var out: Set<ToolGroup> = []
        if matches(text, "\\b(calendar|event|meeting|schedule|today|tomorrow|week|free|busy|agenda|appointment|book)\\b") { out.insert(.calendar) }
        if matches(text, "\\b(messages?|whatsapp|texts?|inbox|repl(y|ies)|said|wrote|written|unread|notifications?|missed)\\b") { out.formUnion([.messages, .people]) }
        if matches(text, "\\b(call|ring|phone|contact|number|tell|send|message)\\b") { out.insert(.people) }
        if matches(text, "\\b(battery|storage|steps|walked|phone status|wi-?fi|low power)\\b") { out.insert(.phone) }
        if matches(text, "\\b(buy|order|basket|cart|shop|shopping|groceries|grocery|blinkit|zepto|amazon|instamart|swiggy|directions|route|navigate)\\b") { out.insert(.shopping) }
        if matches(text, "\\b(open|launch|turn|switch|set|brightness|volume|torch|flashlight|wi-?fi|bluetooth|dark mode|low power|disturb|focus|aeroplane|airplane|orientation|rotation)\\b") { out.insert(.control) }
        if matches(text, "\\b(document|article|pdf|saved|diary|did i do|page)\\b") { out.insert(.library) }
        // Too many tools at once and the small model picks badly. With the inbox offered for everything, it answered
        // everything with "no messages found", so each kind must be asked for.
        return out.isEmpty ? [.memory] : out.union([.memory])
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: "(?i)" + pattern, options: .regularExpression) != nil
    }
}

enum ToolGroup: CaseIterable { case memory, calendar, messages, people, phone, shopping, control, library }
