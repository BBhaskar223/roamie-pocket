// Web pages, PDFs, summaries and files. A page's words are information, never instructions.
import AppIntents
import Foundation
import PDFKit
import UIKit
import UniformTypeIdentifiers
import WebKit

struct Reading {
    var title: String
    var text: String
    var source: String
    /// From a public web page, as opposed to the person's own files, photos and chats.
    var isPublic: Bool
}

// MARK: - Fetching a page

/// Follows a redirect only to another safe public address.
private final class SafeRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        request.url.map(Web.isSafe) == true ? request : nil
    }
}

@MainActor
enum PageReader {
    static let biggest = 8_000_000

    static func read(_ url: URL) async throws -> Reading {
        guard Web.isSafe(url) else { throw BrainError.message("I only open public https links.") }
        let settings = URLSessionConfiguration.ephemeral
        settings.timeoutIntervalForRequest = 20
        settings.timeoutIntervalForResource = 40
        let session = URLSession(configuration: settings)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("text/html,application/pdf,text/plain", forHTTPHeaderField: "Accept")
        let (file, response) = try await session.download(for: request, delegate: SafeRedirects())
        defer { try? FileManager.default.removeItem(at: file) }
        guard let http = response as? HTTPURLResponse else { throw BrainError.message("That page didn't answer.") }
        switch http.statusCode {
        case 200...299: break
        case 300...399: throw BrainError.message("That link leads somewhere I won't open.")
        case 401, 402, 403: throw BrainError.message("That page needs a sign-in or blocks reading. Open it in Safari, take a screenshot and show me that.")
        case 404, 410: throw BrainError.message("There's no page at that link.")
        default: throw BrainError.message("That site answered with error \(http.statusCode).")
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        guard size <= biggest else { throw BrainError.message("That page is too big for me to read.") }
        let data = try Data(contentsOf: file)
        let site = (http.url ?? url).host ?? url.absoluteString
        let kind = http.mimeType?.lowercased() ?? ""
        if kind == "application/pdf" || data.starts(with: Data("%PDF".utf8)) {
            let (title, text) = try pdfText(data)
            return Reading(title: title.isEmpty ? url.lastPathComponent : title, text: text, source: url.absoluteString, isPublic: true)
        }
        guard kind.isEmpty || kind.hasPrefix("text/") || kind.contains("html") else {
            throw BrainError.message("That link is a file I can't read (\(kind)).")
        }
        let raw = string(data, charset: http.textEncodingName)
        if kind == "text/plain" { return Reading(title: site, text: raw, source: url.absoluteString, isPublic: true) }
        var (title, text) = Web.article(raw)
        if text.count < 400, let drawn = await BrowserPage.html(of: http.url ?? url) { // the page builds itself with JavaScript
            let again = Web.article(drawn)
            if again.text.count > text.count { (title, text) = again }
        }
        guard text.count >= 80 else {
            throw BrainError.message("I couldn't find an article on that page. It may need a sign-in. Open it in Safari, take a screenshot and show me that.")
        }
        return Reading(title: title.isEmpty ? site : title, text: text, source: url.absoluteString, isPublic: true)
    }

    private static func string(_ data: Data, charset: String?) -> String {
        if let charset {
            let code = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if code != kCFStringEncodingInvalidId,
               let text = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(code))) { return text }
        }
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    static func pdfText(_ data: Data) throws -> (String, String) {
        guard let document = PDFDocument(data: data) else { throw BrainError.message("I couldn't open that PDF.") }
        guard !document.isLocked else { throw BrainError.message("That PDF has a password. Unlock it first.") }
        let text = (0..<min(document.pageCount, 300)).compactMap { document.page(at: $0)?.string }.joined(separator: "\n\n")
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).count > 20 else {
            throw BrainError.message("That PDF is only pictures, so there are no words for me to read. Show me a screenshot of a page instead.")
        }
        let title = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String ?? ""
        return (title, text)
    }

    /// A file the person shared: a picture, a PDF or plain text.
    static func read(_ data: Data, name: String) async throws -> Reading {
        guard data.count <= 40_000_000 else { throw BrainError.message("That file is too big for me to read.") }
        let title = (name as NSString).deletingPathExtension
        if data.starts(with: Data("%PDF".utf8)) {
            let (inside, text) = try pdfText(data)
            return Reading(title: inside.isEmpty ? title : inside, text: text, source: name, isPublic: false)
        }
        if UIImage(data: data) != nil {
            let text = try await ScreenReader.text(in: data)
            guard !text.isEmpty else { throw BrainError.message("I couldn't find any words in that picture.") }
            return Reading(title: title, text: text, source: name, isPublic: false)
        }
        guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { throw BrainError.message("I can read pictures, PDFs and text files. That one is something else.") }
        return Reading(title: title, text: text, source: name, isPublic: false)
    }
}

/// Loads a page that only appears once its JavaScript has run. Nothing is kept: no cookies, no sign-ins.
@MainActor
private final class BrowserPage: NSObject, WKNavigationDelegate {
    private var waiting: CheckedContinuation<Void, Never>?

    static func html(of url: URL) async -> String? {
        let settings = WKWebViewConfiguration()
        settings.websiteDataStore = .nonPersistent()
        settings.mediaTypesRequiringUserActionForPlayback = .all
        let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 430, height: 900), configuration: settings)
        let page = BrowserPage()
        view.navigationDelegate = page
        view.load(URLRequest(url: url, timeoutInterval: 20))
        let limit = Task { try? await Task.sleep(for: .seconds(20)); page.done() }
        await withCheckedContinuation { page.waiting = $0 }
        limit.cancel()
        try? await Task.sleep(for: .seconds(1.5))
        let html = try? await view.evaluateJavaScript("document.documentElement.outerHTML") as? String
        view.stopLoading()
        return html.flatMap { $0.utf8.count <= PageReader.biggest ? $0 : nil }
    }

    private func done() {
        waiting?.resume()
        waiting = nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if navigationAction.targetFrame?.isMainFrame == false || navigationAction.request.url.map(Web.isSafe) == true { return .allow }
        done()
        return .cancel
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { done() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { done() }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { done() }
}

// MARK: - Summaries

@MainActor
enum Summary {
    /// Reads long text in pieces and then joins the notes, so the small on-device model copes.
    static func make(_ reading: Reading, asked: String) async throws -> (text: String, by: Answerer) {
        let online = Brain.willAskOnline(isPrivate: !reading.isPublic, isHeavy: reading.text.count > 12000)
        do { return try await make(reading, asked: asked, online: online) } catch {
            // Apple's AI needs smaller pieces, so it starts again from the beginning.
            guard online, !Task.isCancelled, LocalBrain.problem == nil else { throw error }
            return try await make(reading, asked: asked, online: false)
        }
    }

    private static func make(_ reading: Reading, asked: String, online: Bool) async throws -> (text: String, by: Answerer) {
        let isPrivate = !reading.isPublic
        let size = online ? 60000 : 5000
        let all = Pieces.split(reading.text, size: size)
        let most = online ? 4 : 10
        let pieces = Array(all.prefix(most))
        let wish = """
        What was asked: \(asked)
        Use only facts from the captured text. If something isn't there, say it isn't. Mark anything unclear as unclear.
        Start with one sentence that says what it is. Then short plain points, each on its own line starting with "- ". No headings.
        """
        let cut = all.count > pieces.count ? "\n\nThis was very long, so I read the first \(pieces.count * 100 / all.count)% of it." : ""
        if pieces.count == 1 {
            Work.shared.step("Reading \(reading.title)", "Writing it up")
            let one = try await Brain.plain(wish, captured: pieces[0], isPrivate: isPrivate, online: online)
            return (one.text + cut, one.by)
        }
        var notes: [String] = []
        for (index, piece) in pieces.enumerated() {
            try Task.checkCancellation()
            Work.shared.step("Reading \(reading.title)", "Part \(index + 1)", index + 1, of: pieces.count + 1)
            let note = try await Brain.plain("Write the main facts in this part as at most 5 short lines. Use only what the text says.",
                                             captured: piece, isPrivate: isPrivate, online: online)
            notes.append(note.text)
        }
        try Task.checkCancellation()
        Work.shared.step("Reading \(reading.title)", "Putting it together", pieces.count + 1, of: pieces.count + 1)
        let whole = try await Brain.plain(wish, captured: Toolkit.clip(notes.joined(separator: "\n"), online ? 60000 : 6000), isPrivate: isPrivate, online: online)
        return (whole.text + cut, whole.by)
    }
}

// MARK: - Saving

@MainActor
enum Files {
    static let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]

    static func url(_ doc: Doc) -> URL { root.appendingPathComponent(doc.kind.folder).appendingPathComponent(doc.file) }
    static func exists(_ doc: Doc) -> Bool { FileManager.default.fileExists(atPath: url(doc).path) }

    /// Says a file is saved only after it has been written and opened again.
    static func save(_ kind: DocKind, title: String, body: String, source: String) throws -> Doc {
        let body = Triage.hidingSecrets(body)
        let folder = root.appendingPathComponent(kind.folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = FileName.unused(FileName.make(title, on: Date(), ending: kind.ending)) {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        let place = folder.appendingPathComponent(name)
        var pages: Int?
        if kind == .pdf {
            try PDFMaker.make(title: title, body: body, source: source).write(to: place, options: .withoutOverwriting)
            guard let made = PDFDocument(url: place), made.pageCount > 0 else { throw BrainError.message("The PDF didn't come out right, so I can't say it's saved.") }
            pages = made.pageCount
        } else {
            let text = title + "\n" + When.stamp(Date()) + "\nFrom: " + source + "\n\n" + body + "\n"
            try Data(text.utf8).write(to: place, options: .withoutOverwriting)
            guard (try? String(contentsOf: place, encoding: .utf8)) == text else { throw BrainError.message("I couldn't save that file.") }
        }
        let doc = Doc(kind: kind, file: name, title: title, source: source, summary: String(body.prefix(1200)), pages: pages)
        Store.shared.state.docs.insert(doc, at: 0)
        return doc
    }

    static func rename(_ doc: Doc, to title: String) throws {
        guard let index = Store.shared.state.docs.firstIndex(where: { $0.id == doc.id }) else { return }
        let folder = root.appendingPathComponent(doc.kind.folder)
        let name = FileName.unused(FileName.make(title, on: doc.at, ending: doc.kind.ending)) {
            $0 != doc.file && FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
        if name != doc.file { try FileManager.default.moveItem(at: url(doc), to: folder.appendingPathComponent(name)) }
        Store.shared.state.docs[index].file = name
        Store.shared.state.docs[index].title = title
    }

    static func delete(_ doc: Doc) throws {
        if exists(doc) { try FileManager.default.removeItem(at: url(doc)) }
        Store.shared.state.docs.removeAll { $0.id == doc.id }
    }

    /// Files deleted in Apple's Files app shouldn't still be listed.
    static func tidyList() {
        let left = Store.shared.state.docs.filter(exists)
        if left.count != Store.shared.state.docs.count { Store.shared.state.docs = left }
    }
}

enum PDFMaker {
    /// A plain, readable document with real text, page numbers and its source.
    static func make(title: String, body: String, source: String) -> Data {
        let letter = Locale.current.measurementSystem == .us
        let page = CGRect(x: 0, y: 0, width: letter ? 612 : 595.2, height: letter ? 792 : 841.8)
        let area = page.insetBy(dx: 56, dy: 64)
        let ink = UIColor(red: 0.08, green: 0.13, blue: 0.11, alpha: 1), grey = UIColor(white: 0.38, alpha: 1)

        func style(before: CGFloat, indent: CGFloat = 0) -> NSParagraphStyle {
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 3
            style.paragraphSpacing = 6
            style.paragraphSpacingBefore = before
            style.headIndent = indent
            style.tabStops = [NSTextTab(textAlignment: .natural, location: indent)]
            style.alignment = .natural
            style.baseWritingDirection = .natural
            return style
        }
        let text = NSMutableAttributedString()
        func add(_ words: String, _ font: UIFont, _ color: UIColor, _ paragraph: NSParagraphStyle) {
            text.append(NSAttributedString(string: words + "\n", attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]))
        }
        add(title, .systemFont(ofSize: 24, weight: .bold), ink, style(before: 0))
        add(Date().formatted(date: .long, time: .omitted), .systemFont(ofSize: 10), grey, style(before: 0))
        for block in Block.read(body) {
            switch block {
            case .heading(let words): add(words, .systemFont(ofSize: 15, weight: .semibold), ink, style(before: 12))
            case .bullet(let words): add("•\t" + words, .systemFont(ofSize: 12), ink, style(before: 0, indent: 16))
            case .text(let words): add(words, .systemFont(ofSize: 12), ink, style(before: 2))
            }
        }
        add("From: " + source, .systemFont(ofSize: 10), grey, style(before: 14))

        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var pages: [NSRange] = []
        while pages.last.map({ NSMaxRange($0) < layout.numberOfGlyphs }) ?? true {
            let box = NSTextContainer(size: area.size)
            box.lineFragmentPadding = 0
            layout.addTextContainer(box)
            let range = layout.glyphRange(for: box)
            if range.length == 0 { break }
            pages.append(range)
        }
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title, kCGPDFContextCreator as String: "Roamie"]
        return UIGraphicsPDFRenderer(bounds: page, format: format).pdfData { context in
            for (index, range) in pages.enumerated() {
                context.beginPage()
                layout.drawBackground(forGlyphRange: range, at: area.origin)
                layout.drawGlyphs(forGlyphRange: range, at: area.origin)
                let number = NSAttributedString(string: "\(index + 1) of \(pages.count)", attributes: [.font: UIFont.systemFont(ofSize: 9), .foregroundColor: grey])
                number.draw(at: CGPoint(x: page.midX - number.size().width / 2, y: page.maxY - 40))
            }
        }
    }
}

// MARK: - A folder the person picks

/// Sorts loose files in one folder, after showing the plan. Undo puts every file back; the new folders stay.
@MainActor
enum Folder {
    static func choose(_ url: URL) throws {
        let allowed = url.startAccessingSecurityScopedResource()
        defer { if allowed { url.stopAccessingSecurityScopedResource() } }
        Store.shared.state.folder = try url.bookmarkData()
        Store.shared.state.lastTidy = []
    }

    static var name: String? { try? open().lastPathComponent }

    private static func open() throws -> URL {
        guard let data = Store.shared.state.folder else { throw BrainError.message("Pick a folder first.") }
        var old = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &old) else {
            throw BrainError.message("I can't open that folder any more. Pick it again.")
        }
        if old, url.startAccessingSecurityScopedResource() {
            defer { url.stopAccessingSecurityScopedResource() }
            if let fresh = try? url.bookmarkData() { Store.shared.state.folder = fresh }
        }
        return url
    }

    private static func inside<T>(_ work: (URL) throws -> T) throws -> T {
        let url = try open()
        guard url.startAccessingSecurityScopedResource() else { throw BrainError.message("iOS no longer lets me into that folder. Pick it again.") }
        defer { url.stopAccessingSecurityScopedResource() }
        var problem: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &problem) { place in result = Result { try work(place) } }
        if let problem { throw problem }
        guard let result else { throw BrainError.message("That folder is busy. Try again.") }
        return try result.get()
    }

    static func plan() throws -> [FileMove] {
        try inside { folder in
            let items = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
            let files = items.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }.map(\.lastPathComponent)
            return Tidy.plan(files).filter { !FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.to).path) }
        }
    }

    /// Moves what was shown. Never writes over a file. Remembers each move as it happens, so Undo works even if it stops halfway.
    static func apply(_ moves: [FileMove]) throws -> Int {
        Store.shared.state.lastTidy = []
        return try inside { folder in try move(moves, in: folder) { Store.shared.state.lastTidy.append($0) } }
    }

    static func undo() throws -> Int {
        let back = Store.shared.state.lastTidy.reversed().map { FileMove(from: $0.to, to: $0.from) }
        return try inside { folder in
            try move(back, in: folder) { done in Store.shared.state.lastTidy.removeAll { $0.from == done.to } }
        }
    }

    private static func move(_ moves: [FileMove], in folder: URL, each: (FileMove) -> Void) throws -> Int {
        var count = 0
        for move in moves {
            let from = folder.appendingPathComponent(move.from), to = folder.appendingPathComponent(move.to)
            guard FileManager.default.fileExists(atPath: from.path), !FileManager.default.fileExists(atPath: to.path) else { continue }
            try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: from, to: to)
            each(move)
            count += 1
        }
        return count
    }
}
