// Clear commands are understood by plain rules, before any AI is asked, so "open WhatsApp" always opens WhatsApp.
// Nothing here touches the phone; Tests/CommandTests.swift covers it all.
import Foundation

private func caught(_ pattern: String, _ text: String) -> [String]? {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
    let ns = text as NSString
    guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
    return (1..<max(match.numberOfRanges, 1)).map { index in
        let range = match.range(at: index)
        return range.location == NSNotFound ? "" : ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private func replacing(_ pattern: String, _ with: String, _ text: String) -> String {
    text.replacingOccurrences(of: "(?i)" + pattern, with: with, options: .regularExpression)
}

// MARK: - What the microphone heard

enum Heard {
    static let vocabulary = ["Roamie", "WhatsApp", "Zepto", "Blinkit", "Swiggy", "Instamart", "Zomato", "Rapido", "PhonePe", "Paytm", "Flipkart", "Amazon", "Instagram", "YouTube"]

    /// Names of apps that speech recognition gets wrong in a known way.
    static func fix(_ text: String) -> String {
        var out = text
        for (pattern, name) in [("\\b(?:s|z|x)[ea]p ?t(?:o|oe|ow|oh)\\b", "Zepto"), ("\\bdepto\\b", "Zepto"), ("\\bblink ?(?:it|et)\\b", "Blinkit"),
                                ("\\binsta ?mar[tk]\\b", "Instamart"), ("\\bwhat(?:'|’)?s ?app\\b", "WhatsApp"), ("\\bsw[ie]+gg?(?:y|ie|i)\\b", "Swiggy"),
                                ("\\bphone ?(?:pe|pay)\\b", "PhonePe")] {
            out = replacing(pattern, name, out)
        }
        return out
    }

    /// The older recogniser can start again from nothing after a pause. This tells a fresh start from a correction.
    static func startedAgain(_ old: String, _ new: String) -> Bool {
        let before = old.lowercased(), after = new.lowercased()
        guard before.count >= 6, after.count * 2 < before.count else { return false }
        return !before.hasPrefix(String(after.prefix(4)))
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let one = Array(a), two = Array(b)
        var row = Array(0...two.count)
        for (i, x) in one.enumerated() {
            var last = row[0]
            row[0] = i + 1
            for (j, y) in two.enumerated() {
                let up = row[j + 1]
                row[j + 1] = min(up + 1, row[j] + 1, last + (x == y ? 0 : 1))
                last = up
            }
        }
        return row[two.count]
    }

    static func plain(_ text: String) -> String {
        String(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// The one entry that sounds closest, if it is close enough to be a mishearing and nothing else is as close.
    static func closest(_ heard: String, in names: [String]) -> String? {
        let wanted = plain(heard)
        guard wanted.count >= 5 else { return nil }
        let allowed = wanted.count >= 8 ? 2 : 1
        let near = names.map { (name: $0, far: distance(wanted, plain($0))) }.filter { $0.far <= allowed }.sorted { $0.far < $1.far }
        guard let best = near.first, !near.dropFirst().contains(where: { $0.far == best.far && plain($0.name) != plain(best.name) }) else { return nil }
        return best.name
    }
}

// MARK: - Apps Roamie knows how to open

struct KnownApp: Equatable {
    var name: String
    var also: [String] = []
    /// Tried in order. A web address counts only when iOS hands it to the app itself.
    var links: [String]
    var storeID: String?
}

enum AppBook {
    static let all: [KnownApp] = [
        KnownApp(name: "WhatsApp", links: ["whatsapp://"]),
        KnownApp(name: "Zepto", links: ["https://www.zepto.com/", "zepto://"], storeID: "1575323645"),
        KnownApp(name: "Blinkit", also: ["Grofers"], links: ["https://blinkit.com/", "blinkit://"], storeID: "960335206"),
        KnownApp(name: "Instamart", also: ["Swiggy Instamart"], links: ["https://www.swiggy.com/instamart/", "swiggy://"], storeID: "989540920"),
        KnownApp(name: "Swiggy", links: ["swiggy://"], storeID: "989540920"),
        KnownApp(name: "Zomato", links: ["https://www.zomato.com/", "zomato://"], storeID: "434613896"),
        KnownApp(name: "Amazon", also: ["Amazon Shopping"], links: ["https://www.amazon.in/", "amazon://"]),
        KnownApp(name: "Flipkart", links: ["https://www.flipkart.com/", "flipkart://"]),
        KnownApp(name: "PhonePe", links: ["phonepe://"], storeID: "1170055821"),
        KnownApp(name: "Google Pay", also: ["GPay", "G Pay"], links: ["gpay://", "tez://"], storeID: "1193357041"),
        KnownApp(name: "Paytm", links: ["paytmmp://", "paytm://"], storeID: "473941634"),
        KnownApp(name: "Rapido", links: ["rapido://"], storeID: "1198464606"),
        KnownApp(name: "Uber", links: ["uber://"], storeID: "368677368"),
        KnownApp(name: "Instagram", also: ["Insta"], links: ["instagram://app"]),
        KnownApp(name: "YouTube", links: ["youtube://"]),
        KnownApp(name: "YouTube Music", links: ["youtubemusic://"]),
        KnownApp(name: "Netflix", links: ["nflx://"]),
        KnownApp(name: "Spotify", links: ["spotify://"]),
        KnownApp(name: "Snapchat", also: ["Snap"], links: ["snapchat://"]),
        KnownApp(name: "Telegram", links: ["tg://"]),
        KnownApp(name: "Facebook", links: ["fb://"]),
        KnownApp(name: "X", also: ["Twitter"], links: ["twitter://"]),
        KnownApp(name: "Discord", links: ["discord://"]),
        KnownApp(name: "LinkedIn", links: ["linkedin://"]),
        KnownApp(name: "Gmail", links: ["googlegmail://"]),
        KnownApp(name: "Chrome", also: ["Google Chrome"], links: ["googlechrome://"]),
        KnownApp(name: "Google Maps", links: ["comgooglemaps://"]),
        KnownApp(name: "Truecaller", links: ["truecaller://"]),
        KnownApp(name: "ChatGPT", links: ["chatgpt://"]),
        KnownApp(name: "Claude", links: ["claude://"]),
        KnownApp(name: "Roblox", links: ["roblox://"]),
        KnownApp(name: "Maps", also: ["Apple Maps"], links: ["maps://"]),
        KnownApp(name: "Messages", also: ["iMessage"], links: ["messages://", "sms:"]),
        KnownApp(name: "Mail", links: ["message://"]),
        KnownApp(name: "Phone", links: ["mobilephone://"]),
        KnownApp(name: "FaceTime", links: ["facetime://"]),
        KnownApp(name: "Camera", links: ["camera://"]),
        KnownApp(name: "Photos", also: ["Gallery"], links: ["photos-redirect://"]),
        KnownApp(name: "Calendar", links: ["calshow://"]),
        KnownApp(name: "Reminders", links: ["x-apple-reminderkit://"]),
        KnownApp(name: "Notes", links: ["mobilenotes://"]),
        KnownApp(name: "Clock", also: ["Alarm", "Alarms"], links: ["clock-alarm://"]),
        KnownApp(name: "Music", also: ["Apple Music"], links: ["music://"]),
        KnownApp(name: "Files", links: ["shareddocuments://"]),
        KnownApp(name: "Settings", also: ["iPhone Settings", "Phone Settings"], links: ["App-prefs:"]),
        KnownApp(name: "App Store", links: ["itms-apps://"]),
        KnownApp(name: "Shortcuts", links: ["shortcuts://"]),
        KnownApp(name: "Weather", links: ["weather://"]),
        KnownApp(name: "Wallet", links: ["shoebox://"]),
        KnownApp(name: "Calculator", links: ["calc://"]),
    ]

    static func find(_ spoken: String) -> KnownApp? {
        let wanted = Heard.plain(spoken)
        guard !wanted.isEmpty else { return nil }
        if let exact = all.first(where: { ([$0.name] + $0.also).map(Heard.plain).contains(wanted) }) { return exact }
        guard let near = Heard.closest(spoken, in: all.map(\.name)) else { return nil }
        return all.first { $0.name == near }
    }
}

// MARK: - Who someone means

struct Person: Codable, Equatable {
    var name: String
    var numbers: [String]
    var nickname: String?
    /// "ending 4732": enough to tell two numbers apart without reading one out.
    var ending: String { numbers.first.map { "ending " + $0.filter(\.isNumber).suffix(4) } ?? "no number" }
}

enum Who: Equatable { case one(Person), choose([Person]), nobody }

enum People {
    private static let families: [Set<String>] = [
        ["dad", "daddy", "papa", "father", "appa", "abba", "pappa", "nanna", "baba"],
        ["mum", "mom", "mummy", "mommy", "amma", "mother", "maa", "ammi"],
        ["brother", "bro", "bhai", "bhaiya", "anna"], ["sister", "sis", "didi", "akka"], ["wife"], ["husband"],
        ["grandma", "grandmother", "nani", "dadi", "ajji"], ["grandpa", "grandfather", "nana", "dada", "thatha"],
    ]

    /// "my Dad" → "dad"
    static func key(_ spoken: String) -> String { Heard.plain(replacing("^my\\s+", "", spoken.trimmingCharacters(in: .whitespacesAndNewlines))) }
    static func isFamily(_ spoken: String) -> Bool { families.contains { $0.contains(key(spoken)) } }
    /// Every word worth looking up for this name.
    static func searches(_ spoken: String) -> [String] {
        let name = replacing("^my\\s+", "", spoken.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let family = families.first(where: { $0.contains(key(spoken)) }) else { return [name] }
        return family.sorted()
    }

    /// A friend's contact called "Hasith Dad" is not the person's own dad, so a family word only counts when it is the whole name.
    static func pick(_ spoken: String, from found: [Person]) -> Who {
        var seen: Set<String> = []
        let each = found.flatMap { person in person.numbers.map { Person(name: person.name, numbers: [$0], nickname: person.nickname) } }.filter {
            seen.insert(String($0.numbers[0].filter(\.isNumber).suffix(10))).inserted
        }
        guard !each.isEmpty else { return .nobody }
        let wanted = isFamily(spoken) ? Set(searches(spoken)) : [key(spoken)]
        let exact = each.filter { wanted.contains(Heard.plain($0.name)) || wanted.contains(Heard.plain($0.nickname ?? "")) }
        if exact.count == 1 { return .one(exact[0]) }
        if !exact.isEmpty { return .choose(exact) }
        return each.count == 1 && !isFamily(spoken) ? .one(each[0]) : .choose(each)
    }

    static func isNo(_ text: String) -> Bool { ["no", "nope", "nah", "none", "neither", "nobody", "notthem", "noneofthem", "noneofthese"].contains(Heard.plain(text)) }

    /// What "dad" may have been saved under when the person told us who that is.
    static func keys(_ spoken: String) -> [String] { isFamily(spoken) ? [key(spoken)] + searches(spoken) : [key(spoken)] }

    /// Reads an answer to "Which one?": yes, the second one, ending 4732, or part of the name.
    static func choice(_ answer: String, from choices: [Person]) -> Person? {
        let text = answer.lowercased()
        if choices.count == 1, caught("^((?:yes|yeah|yep|yup|correct|right|sure|ok|okay|that's (?:him|her|right|the one))\\b.*)$", text) != nil { return choices[0] }
        for (index, word) in ["first|1st", "second|2nd", "third|3rd", "fourth|4th"].enumerated() where index < choices.count {
            if caught("\\b(\(word))\\b", text) != nil { return choices[index] }
        }
        if caught("\\b(last)\\b", text) != nil { return choices.last }
        if isNo(answer) { return nil }
        let digits = text.filter(\.isNumber)
        if digits.count >= 3 {
            let hit = choices.filter { $0.numbers.first?.filter(\.isNumber).hasSuffix(digits) == true }
            return hit.count == 1 ? hit[0] : nil
        }
        let said = Heard.plain(answer)
        guard said.count >= 2, !isFamily(answer) else { return nil } // "dad" is what we asked about, not an answer
        let exact = choices.filter { Heard.plain($0.name) == said }
        if exact.count == 1 { return exact[0] }
        let part = choices.filter { Heard.plain($0.name).contains(said) }
        return part.count == 1 ? part[0] : nil
    }
}

// MARK: - Times inside a sentence

enum Timing {
    private static let numbers = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
                                  "eleven": 11, "twelve": 12, "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40, "forty five": 45, "fifty": 50]

    /// Only when the whole text is a time: "in two minutes", "at 5", "tomorrow at 3 pm", "tonight".
    static func parse(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        var text = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .,!?"))
        text = replacing("\\bhalf an hour\\b", "30 minutes", text)
        text = replacing("\\b(?:a )?couple of\\b", "2", text)
        text = replacing("^in an? ", "in 1 ", text)
        for (word, number) in numbers.sorted(by: { $0.key.count > $1.key.count }) { text = replacing("\\b\(word)\\b", "\(number)", text) }
        text = text.replacingOccurrences(of: "a.m", with: "am").replacingOccurrences(of: "p.m", with: "pm")
        guard !text.isEmpty else { return nil }
        if caught("^(in \\d.*|\\d+ (?:sec|min|hour|day|week).*)$", text) != nil { return When.parse(text, now: now, calendar: calendar) }

        let day = "today|tomorrow|tonight|this morning|this afternoon|this evening|tomorrow morning|tomorrow afternoon|tomorrow evening|tomorrow night"
        if let part = caught("^(?:(\(day)),?\\s*)?(?:(?:at|by)\\s+)?(\\d{1,2})(?:[:.](\\d{2}))?\\s*(am|pm|o'?clock)?(?:\\s+(\(day)))?$", text) {
            return clock(day: part[0].isEmpty ? part[4] : part[0], hour: Int(part[1]) ?? 0, minute: Int(part[2]) ?? 0, half: part[3], now: now, calendar: calendar)
        }
        if caught("^(\(day))$", text) != nil {
            let hour = text.contains("morning") ? 9 : text.contains("afternoon") ? 15 : text.contains("evening") ? 18 : text.contains("night") ? 20 : 10
            guard text != "today", let base = calendar.date(byAdding: .day, value: text.hasPrefix("tomorrow") ? 1 : 0, to: now),
                  let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: base) else { return nil }
            return date > now ? date : nil
        }
        // Anything else, such as "on Friday at 6 pm": Apple's reader must recognise all of it.
        let clean = replacing("^(on|by)\\s+", "", text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue),
              let match = detector.firstMatch(in: clean, range: NSRange(clean.startIndex..., in: clean)),
              match.range.location <= 3, match.range.length >= (clean as NSString).length - 4, let date = match.date, date > now else { return nil }
        return date
    }

    private static func clock(day: String, hour: Int, minute: Int, half: String, now: Date, calendar: Calendar) -> Date? {
        guard hour <= 23, minute <= 59 else { return nil }
        func on(_ add: Int, _ hour: Int) -> Date? {
            calendar.date(byAdding: .day, value: add, to: now).flatMap { calendar.date(bySettingHour: hour, minute: minute, second: 0, of: $0) }
        }
        let late = day.contains("afternoon") || day.contains("evening") || day.contains("night")
        var hours = [hour]
        if half == "am" { hours = [hour % 12] }
        else if half == "pm" || (late && hour < 12) { hours = [hour % 12 + 12] }
        else if hour >= 1, hour <= 12, !day.contains("morning") { hours = [hour % 12, hour % 12 + 12] }
        // "Tomorrow at 5" nearly always means the afternoon; "tomorrow at 9" the morning.
        let nextDay = on(1, hours.count == 1 ? hours[0] : (hour <= 6 || hour == 12 ? hours[1] : hours[0]))
        if day.hasPrefix("tomorrow") { return nextDay }
        let coming = hours.compactMap { on(0, $0) }.first { $0 > now }
        return coming ?? (day.isEmpty ? nextDay : nil)
    }

    /// "stretch in 2 minutes" → ("stretch", then). "tomorrow at 5 to call mum" works too.
    static func split(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> (text: String, date: Date)? {
        let words = text.split(separator: " ").map(String.init)
        let starters: Set<String> = ["in", "at", "on", "by", "tomorrow", "tonight", "today", "this", "next"]
        for index in words.indices where index > 0 && starters.contains(words[index].lowercased()) {
            if let date = parse(words[index...].joined(separator: " "), now: now, calendar: calendar) { return (words[..<index].joined(separator: " "), date) }
        }
        for index in words.indices where index > 0 && index < words.count - 1 && ["to", "about", "that"].contains(words[index].lowercased()) {
            if let date = parse(words[..<index].joined(separator: " "), now: now, calendar: calendar) { return (words[(index + 1)...].joined(separator: " "), date) }
        }
        return nil
    }
}

// MARK: - Commands

enum Command: Equatable {
    case open(KnownApp)
    case unknownApp(String)
    /// `text` is empty when they didn't say what to write.
    case message(to: String, text: String, sms: Bool)
    /// "tell Sam I'm late": the name and the words are still one piece.
    case tell(String, sms: Bool)
    case call(String)
    case shop(String, item: String)
    case directions(String)
    case setting(String, String)
    /// `due` is nil when no time was said.
    case remind(String, due: Date?)
    case cancel

    static func read(_ raw: String, now: Date = Date(), calendar: Calendar = .current) -> Command? {
        guard raw.count <= 400, !raw.contains("://") else { return nil }
        var text = raw.replacingOccurrences(of: "’", with: "'").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " .!,"))
        if caught("^((?:no,? )?(?:cancel|never ?mind|forget it|leave it|stop)(?: (?:that|it))?)$", text) != nil { return .cancel }
        text = replacing("^(?:(?:hey|hi|ok|okay|please|roamie|can you|could you|would you|will you|just|now|so|no|um|uh|then|it's fine|that's fine|i want you to|i need you to|i'd like you to|i want to)\\b[,.!]*\\s+)+", "", text)
        text = replacing(",? please$", "", text)
        let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: " .!,?"))

        if let found = reminder(bare, now: now, calendar: calendar) { return found }
        // "Open WhatsApp and send a message to Sam": the second half is what they want.
        if let both = caught("^(?:open(?: up)?|launch|go to|go on|use)[, ]+(?:my |the )?(.+?)(?: app)?,? (?:and|then|to)(?: then)? (.+)$", text), let app = AppBook.find(both[0]) {
            if let shop = shopName(app.name) {
                let rest = both[1].trimmingCharacters(in: CharacterSet(charactersIn: " .!,?"))
                if let item = caught("^(?:add|order|buy|get|find|search(?: for)?|look for|put)\\s+(?:me\\s+)?(.+?)(?:\\s+(?:to|in|into)\\s+(?:my |the )?(?:cart|basket|bag|app))?$", rest) {
                    return .shop(shop, item: thing(item[0]))
                }
            } else if let then = readMessage(both[1], sms: app.name == "Messages") ?? readCall(both[1]) { return then }
        }
        if let found = readMessage(text, sms: false) { return found }
        if let found = readShop(bare) { return found }
        if let place = caught("^(?:take me to|(?:get )?directions? to|navigate to|route to|drive me to|how do i get to|(?:show|give) me (?:the )?(?:way|directions?|route) to)\\s+(.+)$", bare) { return .directions(place[0]) }
        if let found = readSetting(bare) { return found }
        if let found = readCall(bare) { return found }
        if let wanted = caught("^(open(?: up)?|launch|start(?: up)?|go to|pull up|bring up)[, ]+(?:up )?(?:the |my )?(.+?)(?: app)?$", bare) {
            if let app = AppBook.find(wanted[1]) { return .open(app) }
            let sure = wanted[0].lowercased().hasPrefix("open") || wanted[0].lowercased() == "launch"
            if sure, wanted[1].split(separator: " ").count <= 3, caught("\\b(basket|inbox|chat|file|document|pdf)\\b", wanted[1]) == nil { return .unknownApp(wanted[1]) }
        }
        return nil
    }

    // MARK: Pieces

    private static func reminder(_ text: String, now: Date, calendar: Calendar) -> Command? {
        guard let said = caught("^(?:remind me|(?:set|make|create|add)(?: me)? (?:a |an )?(?:new )?reminder(?: for me)?|don't let me forget)\\b\\s*(.*)$", text) else { return nil }
        // A repeat, or "when I get home", needs more thought than these rules have.
        guard caught("\\b(every|each|daily|weekly|monthly|weekdays?|when|whenever|before|after)\\b", said[0]) == nil else { return nil }
        let rest = replacing("^(?:to|that|about|for)\\s+", "", said[0])
        guard !rest.isEmpty else { return nil }
        if let found = Timing.split(rest, now: now, calendar: calendar) { return .remind(replacing("^(?:to|that|about)\\s+", "", found.text), due: found.date) }
        return .remind(rest, due: nil)
    }

    private static let nobody = "(?:me|us|him|her|them|you|it|a|an|the|about|from|message|messages|everyone|what|when|is|if)\\b"

    private static func readMessage(_ raw: String, sms wantsSMS: Bool) -> Command? {
        var text = raw, sms = wantsSMS || caught("^(text)\\b", raw) != nil
            || caught("^(?:send|write|shoot|drop) (?:a |an |the )?(text|sms)\\b", raw) != nil
        if let app = caught("\\s+(?:on|in|via|through|using|by)\\s+(?:my )?(whatsapp|imessage|messages|sms|text)[.!]*$", text) {
            sms = app[0].lowercased() != "whatsapp"
            text = replacing("\\s+(?:on|in|via|through|using|by)\\s+(?:my )?(?:whatsapp|imessage|messages|sms|text)[.!]*$", "", text)
        }
        let kind = "(?:(?:whatsapp|text|sms|quick) )?(?:message|msg|text|whatsapp|sms)"
        if let part = caught("^(?:send|write|shoot|drop) (?:a |the )?\(kind) saying (.+) to (my \\w+|\\w+)$", text) { return .message(to: part[1], text: part[0], sms: sms) }
        if let part = caught("^(?:send|write|shoot|drop|draft|type) (?:a |an |the |another )?\(kind) to (.+?)(?:[,:]? (?:saying|that says|which says|telling (?:him|her|them)|and say|and tell (?:him|her|them)|to say|that)(?: that)?[:,]? (.+))?$", text) {
            guard part[0].split(separator: " ").count <= 4 else { return nil }
            return .message(to: name(part[0]), text: part[1], sms: sms)
        }
        if let part = caught("^(?:send|text|message|whatsapp|msg) (?!\(nobody))(.+?) (?:a \(kind) )?(?:saying|that says|to say|and say)(?: that)?[:,]? (.+)$", text), part[0].split(separator: " ").count <= 4 {
            return .message(to: name(part[0]), text: part[1], sms: sms)
        }
        if let part = caught("^(?:say|send) (?!the\\b|a\\b|an\\b|this\\b|that\\b|it\\b|my\\b|money\\b|₹|rs\\b|\\d)(.{1,60}?) to (my \\w+|\\w+(?: \\w+)?)$", text) {
            return .message(to: name(part[1]), text: part[0], sms: sms)
        }
        if let part = caught("^(tell|text|message|whatsapp|msg) (?!\(nobody))(.+)$", text) { return .tell(part[1], sms: sms) }
        return nil
    }

    /// Splits "Sam Smith I'm late" with the help of the contact list. One word is the name when nothing longer is known.
    static func split(_ joined: String, isName: (String) -> Bool) -> (name: String, text: String) {
        let words = joined.split(separator: " ").map(String.init)
        var count = words.first?.lowercased() == "my" ? 2 : 1
        if count == 1 {
            for longer in [3, 2] where words.count >= longer && isName(name(words.prefix(longer).joined(separator: " "))) { count = longer; break }
        }
        let rest = words.dropFirst(count).joined(separator: " ")
        return (name(words.prefix(count).joined(separator: " ")), replacing("^(?:that|to say|saying|to)[:,]? ", "", rest))
    }

    private static func readCall(_ text: String) -> Command? {
        let clean = replacing("\\s+(?:on|in|using|via)\\s+(?:whatsapp|the phone|my phone|speaker)$", "", text.trimmingCharacters(in: CharacterSet(charactersIn: " .!,?")))
        guard let part = caught("^(?:call(?: up)?|ring|dial|make a (?:phone )?call to) (?!(?:me|us|him|her|them|it|this|that|a|an|off|back|history|logs?)\\b)(.+)$", clean)
                ?? caught("^give (?!me\\b|us\\b)(.+) a (?:call|ring)$", clean), part[0].split(separator: " ").count <= 4 else { return nil }
        return .call(name(part[0]))
    }

    private static let shops = "(zepto|blinkit|amazon|flipkart|swiggy instamart|instamart|swiggy)"

    private static func shopName(_ raw: String) -> String? {
        let name = raw.lowercased()
        if name.contains("swiggy") || name == "instamart" { return "instamart" }
        return ["zepto", "blinkit", "amazon", "flipkart"].contains(name) ? name : nil
    }

    private static func readShop(_ text: String) -> Command? {
        if let part = caught("^(?:add|put|order|buy|get|find|search(?: for)?|look for|look up|show)\\s+(?:me\\s+)?(.+?)\\s+(?:to|on|from|in|into|at|using|with|through|via)\\s+(?:my |the )?\(shops)(?:'s)?(?:\\s+(?:app|cart|basket|bag|list|\(shops)))*$", text),
           let shop = shopName(part[1]) { return .shop(shop, item: thing(part[0])) }
        if let part = caught("^(?:search|check|look on)\\s+\(shops)\\s+for\\s+(.+)$", text), let shop = shopName(part[0]) { return .shop(shop, item: thing(part[1])) }
        return nil
    }

    private static func readSetting(_ text: String) -> Command? {
        if let part = caught("^(?:turn|switch) (on|off) (?:the |my )?(.+)$", text), PhoneControl.command(part[1], part[0]) != nil { return .setting(part[1], part[0].lowercased()) }
        if let part = caught("^(?:turn|switch) (?:the |my )?(.+?) (on|off)$", text), PhoneControl.command(part[0], part[1]) != nil { return .setting(part[0], part[1].lowercased()) }
        if let part = caught("^(enable|disable) (?:the |my )?(.+)$", text), PhoneControl.command(part[1], part[0]) != nil { return .setting(part[1], part[0].lowercased() == "enable" ? "on" : "off") }
        if let part = caught("^(?:set|turn|change|put) (?:the |my )?(brightness|volume) (?:up |down )?(?:to|at) (\\d{1,3}) ?(?:%|percent)?$", text), PhoneControl.command(part[0], part[1]) != nil { return .setting(part[0], part[1]) }
        return nil
    }

    private static func thing(_ item: String) -> String { replacing("^(?:some|a|an|the|any)\\s+", "", item) }
    private static func name(_ raw: String) -> String { raw.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?:\"")) }
}

// MARK: - Answers that say more than was done

enum Honest {
    static let cannot = "I haven't done that, and I'm not sure I can. I can open apps, write WhatsApp messages, call people, set reminders and search shops. Try “Message Sam saying hi” or “Open Zepto”."

    /// "Done!" or "I sent it" when no tool did anything.
    static func claims(_ reply: String) -> Bool {
        let done = "sent|saved|set|made|created|drafted|added|scheduled|opened|ordered|called|messaged|booked"
        return caught("(^(?:all )?done\\b|\\bi(?:'ve| have|’ve)?(?: just)? (?:\(done))\\b|\\b(?:reminder|message|event|alarm|call|order|draft|text)s? (?:was|were|has been|have been) (?:\(done))\\b|^(?:opening|sending|calling|ordering|messaging)\\b)", reply) != nil
    }

    /// "Let me check" or "Got it, send a message to your dad" and then nothing: the job isn't done when the answer ends.
    static func promises(_ reply: String) -> Bool {
        caught("(\\b(?:let me|i(?:'|’)?ll|i will|i(?:'|’)?m going to)(?: just| first| now| go)? (?:check|see|look|find|search|send|open|add|message|call|do|get|try|write)\\b)", reply) != nil
            || (reply.count < 90 && caught("^((?:got it|alright|okay|ok|sure)\\b[ ,.!—–-]+(?:send|open|add|call|message|got it|i|we|first)\\b)", reply) != nil)
    }

    /// Someone asking about something may well be told "your reminder was set for 5".
    static func isQuestion(_ text: String) -> Bool {
        text.hasSuffix("?") || caught("^(what|when|where|who|which|why|how|did|do|does|is|are|was|were|have|has)\\b", text) != nil
    }
}

extension Route {
    /// A reminder is only saved when one was asked for, or promised, in the person's own words.
    static func wantsReminder(_ text: String, after last: String = "") -> Bool {
        if caught("\\b(didn't|did not|don't|do not|never|stop|without)\\b.{0,30}\\b(remind\\w*)\\b", text.replacingOccurrences(of: "’", with: "'")) != nil { return false }
        if caught("\\b(remind\\w*|remember to|let me forget|to-?do|i(?:'ll| will| must| have to| need to| promised)|save (?:it|that|this))\\b", text.replacingOccurrences(of: "’", with: "'")) != nil { return true }
        return caught("\\b(remind)", last) != nil && (caught("^(yes|yeah|yep|sure|ok|okay|please|do it|go ahead)\\b", text) != nil || Timing.parse(text) != nil)
    }
}
