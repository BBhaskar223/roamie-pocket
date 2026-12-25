// Plain rules for web pages and documents: which links are safe to open, reading an article out of a page, splitting
// long text, and naming files. No network and no phone access, so the tests cover it.
import Foundation

enum DocKind: String, Codable, CaseIterable {
    case pdf, summary, note
    var folder: String {
        switch self {
        case .pdf: return "PDFs"
        case .summary: return "Summaries"
        case .note: return "Notes"
        }
    }
    var ending: String { self == .pdf ? "pdf" : "txt" }
}

/// What a request wants done with a page or a text.
struct DocWish: Equatable {
    var link: URL?
    var save: DocKind?
    /// About the last answer or the whole chat, not something new.
    var pointsBack = false

    static func read(_ text: String) -> DocWish {
        func has(_ pattern: String) -> Bool { text.range(of: "(?i)" + pattern, options: .regularExpression) != nil }
        var wish = DocWish(link: Web.link(in: text))
        // Only when asked to make one, so "what does the PDF say?" doesn't create a file.
        let making = has("\\b(make|create|turn|save|export|write|give|send|put|convert|need|want|get)\\b")
        if making && has("\\bpdf\\b") { wish.save = .pdf }
        else if has("\\bsave\\b") && has("\\bsummar(y|ise|ize)\\b") { wish.save = .summary }
        else if has("\\b(save|make|write|keep)\\b.{0,30}\\bnote\\b") { wish.save = .note }
        wish.pointsBack = wish.link == nil && wish.save != nil && has("\\b(this|that|it|our chat|the chat|conversation|your answer|above)\\b")
        return wish
    }
}

enum Web {
    static func link(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in detector.matches(in: text, options: [], range: range) {
            guard let url = match.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { continue }
            if parts.scheme?.lowercased() == "http" { parts.scheme = "https" }
            if let clean = parts.url, isSafe(clean) { return clean }
        }
        return nil
    }

    /// Public https sites only. Never the home network, this iPhone, or an address with a password in it.
    static func isSafe(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              var host = parts.host?.lowercased(), !host.isEmpty else { return false }
        if host.hasSuffix(".") { host.removeLast() }
        guard host.contains("."), !host.contains(":"), !host.contains("[") else { return false }
        let last = host.split(separator: ".").last ?? ""
        guard last.contains(where: \.isLetter), !last.hasPrefix("0x") else { return false } // a bare IP address
        return !["local", "localhost", "internal", "lan", "home", "arpa", "test"].contains(String(last))
    }

    /// The title and readable words of a page, with headings as "## " and list items as "- ".
    static func article(_ html: String) -> (title: String, text: String) {
        let title = first("<title[^>]*>(.*?)</title>", in: html) ?? ""
        var body = html
        for tag in ["script", "style", "noscript", "template", "svg", "iframe", "form", "nav", "footer", "aside", "head", "button"] {
            body = swap("<\(tag)\\b[^>]*>.*?</\(tag)\\s*>", in: body, with: " ")
        }
        body = swap("<!--.*?-->", in: body, with: " ")
        for tag in ["article", "main"] {
            if let inner = first("<\(tag)\\b[^>]*>(.*)</\(tag)\\s*>", in: body), plain(inner).count > 400 { return (plain(title), plain(inner)) }
        }
        return (plain(title), plain(body))
    }

    private static func plain(_ html: String) -> String {
        var text = swap("\\s+", in: html, with: " ")
        text = swap("<h[1-6]\\b[^>]*>", in: text, with: "\n\n## ")
        text = swap("<li\\b[^>]*>", in: text, with: "\n- ")
        text = swap("<(p|div|section|article|tr|blockquote|ul|ol|table|pre)\\b[^>]*>|</(p|h[1-6]|div|section|blockquote|ul|ol|table|pre)>", in: text, with: "\n\n")
        text = swap("<br\\s*/?>", in: text, with: "\n")
        text = swap("</t[dh]>", in: text, with: " | ")
        text = decode(swap("<[^>]*>", in: text, with: ""))
        let lines = text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        var out: [String] = []
        for line in lines where !["-", "##", "|"].contains(line) {
            if line.isEmpty && (out.last ?? "").isEmpty { continue }
            out.append(line)
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decode(_ text: String) -> String {
        guard text.contains("&"), let regex = try? NSRegularExpression(pattern: "&(#x[0-9a-fA-F]{1,6}|#\\d{1,7}|[a-zA-Z]{2,8});") else { return text }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—", "hellip": "…", "rsquo": "’",
                     "lsquo": "‘", "rdquo": "”", "ldquo": "“", "bull": "•", "middot": "·", "pound": "£", "euro": "€", "copy": "©", "reg": "®",
                     "trade": "™", "deg": "°", "times": "×", "eacute": "é", "egrave": "è", "uuml": "ü", "ouml": "ö", "auml": "ä", "frac12": "½"]
        let ns = text as NSString
        var out = ""
        var place = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: place, length: match.range.location - place))
            let code = ns.substring(with: match.range(at: 1))
            var value = named[code]
            if code.hasPrefix("#") {
                let hex = code.lowercased().hasPrefix("#x")
                value = UInt32(code.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            }
            out += value ?? ns.substring(with: match.range)
            place = match.range.location + match.range.length
        }
        return out + ns.substring(from: place)
    }

    private static let options: NSRegularExpression.Options = [.caseInsensitive, .dotMatchesLineSeparators]

    private static func swap(_ pattern: String, in text: String, with new: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: new)
    }

    private static func first(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
}

enum Pieces {
    /// Cuts at paragraph ends where it can, so the small on-device model can read a long page bit by bit.
    static func split(_ text: String, size: Int) -> [String] {
        var out: [String] = []
        var now = ""
        for paragraph in text.components(separatedBy: "\n") {
            var rest = Substring(paragraph)
            repeat {
                let part = rest.prefix(size)
                rest = rest.dropFirst(size)
                if !now.isEmpty && now.count + part.count + 1 > size { out.append(now); now = "" }
                now += (now.isEmpty ? "" : "\n") + part
            } while !rest.isEmpty
        }
        if !now.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { out.append(now) }
        return out
    }
}

/// A simple document: what a PDF page or a chat bubble needs to lay out.
enum Block: Equatable {
    case heading(String), bullet(String), text(String)

    static func read(_ source: String) -> [Block] {
        source.components(separatedBy: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            if line.hasPrefix("#") {
                let title = clean(line.trimmingCharacters(in: CharacterSet(charactersIn: "# ")))
                return title.isEmpty ? nil : .heading(title)
            }
            for mark in ["- ", "* ", "• "] where line.hasPrefix(mark) { return .bullet(clean(String(line.dropFirst(2)))) }
            return .text(clean(line))
        }
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "").trimmingCharacters(in: .whitespaces)
    }
}

enum FileName {
    static func make(_ title: String, on date: Date, ending: String, calendar: Calendar = .current) -> String {
        "\(Notice.key(date, calendar: calendar)) \(safe(title)).\(ending)"
    }

    static func safe(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.newlines).union(.controlCharacters)
        let words = title.components(separatedBy: bad).joined(separator: " ").split(separator: " ").joined(separator: " ")
        let clean = String(words.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return clean.isEmpty ? "Untitled" : clean
    }

    /// Adds 2, 3 and so on instead of ever writing over a file.
    static func unused(_ name: String, exists: (String) -> Bool) -> String {
        guard exists(name) else { return name }
        let base = (name as NSString).deletingPathExtension
        let ending = (name as NSString).pathExtension
        for number in 2...999 {
            let next = "\(base) \(number)" + (ending.isEmpty ? "" : "." + ending)
            if !exists(next) { return next }
        }
        return "\(base) \(UUID().uuidString.prefix(8))" + (ending.isEmpty ? "" : "." + ending)
    }
}
