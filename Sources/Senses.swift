// Hearing (on this iPhone only), speaking, and reading text out of a screenshot.
import AVFoundation
import Speech
import Vision

/// Something that turns microphone sound into words. `update` gets all the words so far, and true once they are final.
private protocol Ear: AnyObject {
    /// The person stopped talking: give the last words, then say it's final.
    func finish()
    func cancel()
}

@MainActor
final class Listener: ObservableObject {
    static let shared = Listener()
    @Published var words = ""
    @Published private(set) var listening = false
    @Published var problem: String?
    private var engine: AVAudioEngine?
    private var ear: Ear?
    private var triesNewer = true
    private var usedNewer = false
    private var starting = false
    private var closing = false
    private var round = 0
    private var silence: Task<Void, Never>?
    private var finished: ((String) -> Void)?

    /// Listens until a pause, then hands over what was said.
    func start(then done: @escaping (String) -> Void) async {
        guard !listening, !starting, !closing else { return }
        starting = true
        defer { starting = false }
        problem = nil
        guard await Self.speechAllowed(), await AVAudioApplication.requestRecordPermission() else {
            problem = "Allow Microphone and Speech Recognition for Roamie in iOS Settings."
            return
        }
        round += 1
        let mine = round
        let update: @Sendable (String?, Bool) -> Void = { [weak self] text, ended in
            Task { @MainActor [weak self] in self?.heard(text, ended: ended, round: mine) }
        }
        let names = Array((Heard.vocabulary + Store.shared.state.settings.importantPeople + PhoneData.shared.names).prefix(100))
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            // A new engine each time: an old one can still expect the sound format from before Roamie spoke.
            let engine = AVAudioEngine()
            self.engine = engine
            let format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw BrainError.message("No microphone found.") }
            if triesNewer, let newer = try? await NewerEar(names: names, node: engine.inputNode, format: format, update: update) {
                ear = newer
                usedNewer = true
            } else {
                ear = try OlderEar(names: names, node: engine.inputNode, format: format, update: update)
                usedNewer = false
            }
            engine.prepare()
            try engine.start()
            words = ""
            finished = done
            listening = true
            Island.shared.show(.listening, "Listening", "Say what you need", buttons: .listening)
            waitForSilence(8)
        } catch {
            problem = "Couldn't start listening: \(error.localizedDescription)"
            ear?.cancel()
            ear = nil
            closeMicrophone()
            Island.shared.hide()
        }
    }

    func stop(send: Bool) {
        guard listening else { return }
        silence?.cancel()
        listening = false
        closeMicrophone()
        guard send else {
            ear?.cancel()
            ear = nil
            finished = nil
            Island.shared.hide()
            return
        }
        // The final wording is better than the last guess, so it gets a moment to arrive.
        closing = true
        ear?.finish()
        let mine = round
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            self?.deliver(mine)
        }
    }

    private func closeMicrophone() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func heard(_ text: String?, ended: Bool, round: Int) {
        guard round == self.round, listening || closing else { return }
        if let text, !text.isEmpty, text != words {
            words = text
            if listening { waitForSilence(1.8) }
        }
        guard ended else { return }
        if listening { stop(send: true) }
        deliver(round)
    }

    private func deliver(_ round: Int) {
        guard closing, round == self.round else { return }
        closing = false
        ear?.cancel()
        ear = nil
        let done = finished
        finished = nil
        let said = Heard.fix(words.trimmingCharacters(in: .whitespacesAndNewlines))
        words = ""
        guard !said.isEmpty else {
            // Nothing came through. The other recogniser gets the next try.
            triesNewer = !usedNewer
            problem = "I didn't catch that. Tap the microphone and try again."
            Island.shared.hide()
            return
        }
        done?(said)
    }

    private func waitForSilence(_ seconds: Double) {
        silence?.cancel()
        silence = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.stop(send: true)
        }
    }

    nonisolated private static func speechAllowed() async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) }
        }
    }
}

/// Apple's newer on-device model, much better at ordinary speech. iOS downloads it once per language.
private final class NewerEar: Ear, @unchecked Sendable {
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private var reader: Task<Void, Never>?

    init(names: [String], node: AVAudioInputNode, format: AVAudioFormat, update: @escaping @Sendable (String?, Bool) -> Void) async throws {
        guard SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current) else {
            throw BrainError.message("Not on this iPhone.")
        }
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults], attributeOptions: [])
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
            // Fetched in the background. Until it's here, the older one listens.
            Task.detached { try? await AssetInventory.assetInstallationRequest(supporting: [transcriber])?.downloadAndInstall() }
            throw BrainError.message("Still downloading.")
        }
        guard let wanted = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let converter = AVAudioConverter(from: format, to: wanted) else { throw BrainError.message("No matching sound format.") }
        converter.primeMethod = .none
        let (sound, input) = AsyncStream<AnalyzerInput>.makeStream()
        self.input = input
        analyzer = SpeechAnalyzer(modules: [transcriber])
        let context = AnalysisContext()
        context.contextualStrings[.general] = names
        try? await analyzer.setContext(context)
        try await analyzer.start(inputSequence: sound)
        reader = Task {
            var sure = "", now = ""
            do {
                for try await result in transcriber.results {
                    let piece = String(result.text.characters)
                    if result.isFinal { sure += piece; now = "" } else { now = piece }
                    update((sure + now).trimmingCharacters(in: .whitespacesAndNewlines), false)
                }
            } catch {}
            update(nil, true)
        }
        Self.connect(node, format, wanted, converter, input)
    }

    // Arrives on an audio thread.
    private static func connect(_ node: AVAudioInputNode, _ format: AVAudioFormat, _ wanted: AVAudioFormat, _ converter: AVAudioConverter,
                                _ input: AsyncStream<AnalyzerInput>.Continuation) {
        node.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
            let room = AVAudioFrameCount((Double(buffer.frameLength) * wanted.sampleRate / format.sampleRate).rounded(.up)) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat: wanted, frameCapacity: room) else { return }
            let once = Once()
            var problem: NSError?
            converter.convert(to: out, error: &problem) { _, status in
                if once.used { status.pointee = .noDataNow; return nil }
                once.used = true
                status.pointee = .haveData
                return buffer
            }
            if problem == nil, out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
        }
    }

    private final class Once: @unchecked Sendable { var used = false }

    func finish() {
        input.finish()
        let analyzer = analyzer
        Task { try? await analyzer.finalizeAndFinishThroughEndOfInput() }
    }

    func cancel() {
        input.finish()
        reader?.cancel()
        let analyzer = analyzer
        Task { await analyzer.cancelAndFinishNow() }
    }
}

/// The recogniser every iPhone has. Also kept on the device: a language without an offline version is refused, not sent away.
private final class OlderEar: Ear, @unchecked Sendable {
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?

    private final class Memory: @unchecked Sendable { var kept = "", last = "" }

    init(names: [String], node: AVAudioInputNode, format: AVAudioFormat, update: @escaping @Sendable (String?, Bool) -> Void) throws {
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else { throw BrainError.message("Speech recognition isn't available right now.") }
        guard recognizer.supportsOnDeviceRecognition else {
            throw BrainError.message("This language has no offline speech recognition. Use the keyboard's microphone instead.")
        }
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.contextualStrings = names
        let memory = Memory()
        task = recognizer.recognitionTask(with: request) { result, error in
            var all: String?
            if let text = result?.bestTranscription.formattedString, !text.isEmpty {
                if Heard.startedAgain(memory.last, text) { memory.kept += memory.last + " " }
                memory.last = text
                all = memory.kept + text
            }
            update(all, error != nil || result?.isFinal == true)
        }
        let request = request
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    }

    func finish() { request.endAudio() }
    func cancel() { request.endAudio(); task?.cancel() }
}

// MARK: - Speaking

/// One voice this iPhone offers. Apple doesn't give apps Siri's own voice; the ones you download are the closest.
struct VoiceChoice: Identifiable, Equatable {
    var id: String
    var name: String
    var language: String
    var quality: Int // 1 basic, 2 enhanced, 3 premium
    var label: String { quality == 3 ? "Premium" : quality == 2 ? "Enhanced" : "Basic" }

    /// The best sounding first, then the person's own accent.
    static func sorted(_ all: [VoiceChoice], for language: String) -> [VoiceChoice] {
        let mine = all.filter { $0.language.prefix(2) == language.prefix(2) }
        return mine.sorted { a, b in
            if a.quality != b.quality { return a.quality > b.quality }
            if (a.language == language) != (b.language == language) { return a.language == language }
            return a.name < b.name
        }
    }
}

@MainActor
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = Speaker()
    private let voice = AVSpeechSynthesizer()
    private var after: (() -> Void)?
    private var current: ObjectIdentifier?

    override init() {
        super.init()
        voice.delegate = self
    }

    /// Kept, because asking iOS for the list is slow. `fresh` looks again, for a voice that was just downloaded.
    private static var known: [VoiceChoice] = []

    static func voices(fresh: Bool = false) -> [VoiceChoice] {
        if !fresh, !known.isEmpty { return known }
        let all = AVSpeechSynthesisVoice.speechVoices().filter {
            !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice) && !$0.identifier.contains("eloquence")
        }.map { VoiceChoice(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality == .premium ? 3 : $0.quality == .enhanced ? 2 : 1) }
        known = VoiceChoice.sorted(all, for: AVSpeechSynthesisVoice.currentLanguageCode())
        return known
    }

    func say(_ text: String, using chosen: String? = nil, then: (() -> Void)? = nil) {
        hush()
        let plain = text.replacingOccurrences(of: "[*_`#•]", with: "", options: .regularExpression)
        guard !plain.isEmpty else { then?(); return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        try? session.setActive(true)
        let words = AVSpeechUtterance(string: plain)
        let wanted = chosen ?? Store.shared.state.settings.voice
        words.voice = wanted.flatMap(AVSpeechSynthesisVoice.init(identifier:)) ?? Self.voices().first.flatMap { AVSpeechSynthesisVoice(identifier: $0.id) }
        after = then
        current = ObjectIdentifier(words)
        voice.speak(words)
    }

    func hush() {
        after = nil
        current = nil
        if voice.isSpeaking { voice.stopSpeaking(at: .immediate) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let ended = ObjectIdentifier(utterance)
        Task { @MainActor in
            guard ended == self.current else { return }
            self.current = nil
            // Gives music its volume back.
            if !Listener.shared.listening { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
            let next = self.after
            self.after = nil
            next?()
        }
    }
}

enum ScreenReader {
    static func text(in image: Data) async throws -> String {
        let found = try await RecognizeTextRequest().perform(on: image)
        return found.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
