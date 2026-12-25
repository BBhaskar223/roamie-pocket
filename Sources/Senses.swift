// Hearing (on-device speech), speaking, and reading text out of a screenshot.
import AVFoundation
import Speech
import Vision

@MainActor
final class Listener: ObservableObject {
    static let shared = Listener()
    @Published var words = ""
    @Published var listening = false
    @Published var problem: String?
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var silence: Task<Void, Never>?
    private var finished: ((String) -> Void)?

    /// Listens until a pause, then hands over what was said.
    func start(then done: @escaping (String) -> Void) async {
        guard !listening else { return }
        problem = nil
        guard await Self.speechAllowed(), await AVAudioApplication.requestRecordPermission() else {
            problem = "Allow Microphone and Speech Recognition for Roamie in iOS Settings."
            return
        }
        guard let recognizer = SFSpeechRecognizer(), recognizer.isAvailable else {
            problem = "Speech recognition isn't available right now."
            return
        }
        // Speech stays on the iPhone. A language without an offline recognizer isn't sent to a server instead.
        guard recognizer.supportsOnDeviceRecognition else {
            problem = "This language has no offline speech recognition. Use the keyboard's microphone instead."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.duckOthers, .defaultToSpeaker])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            let format = engine.inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else { throw BrainError.message("No microphone found.") }
            Self.connect(engine.inputNode, format: format, to: request)
            engine.prepare()
            try engine.start()
            self.request = request
            words = ""
            finished = done
            listening = true
            Island.shared.show(.listening, "Listening", "Say what you need", buttons: .listening)
            task = Self.recognize(recognizer, request) { [weak self] text, ended in
                Task { @MainActor in self?.heard(text, ended: ended) }
            }
            waitForSilence(6)
        } catch {
            problem = "Couldn't start listening: \(error.localizedDescription)"
            stop(send: false)
        }
    }

    func stop(send: Bool) {
        silence?.cancel()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        listening = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let done = finished
        finished = nil
        let said = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if send, !said.isEmpty { done?(said) } else { Island.shared.hide() }
    }

    private func heard(_ text: String?, ended: Bool) {
        guard listening else { return }
        if let text, text != words { words = text; waitForSilence(1.8) }
        if ended { stop(send: true) }
    }

    private func waitForSilence(_ seconds: Double) {
        silence?.cancel()
        silence = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.stop(send: true)
        }
    }

    // These callbacks arrive on audio and speech threads, so they are made outside the main actor.
    nonisolated private static func connect(_ node: AVAudioInputNode, format: AVAudioFormat, to request: SFSpeechAudioBufferRecognitionRequest) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    }

    nonisolated private static func recognize(_ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
                                              _ update: @escaping @Sendable (String?, Bool) -> Void) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            update(result?.bestTranscription.formattedString, error != nil || result?.isFinal == true)
        }
    }

    nonisolated private static func speechAllowed() async -> Bool {
        await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0 == .authorized) }
        }
    }
}

@MainActor
final class Speaker {
    static let shared = Speaker()
    private let voice = AVSpeechSynthesizer()

    func say(_ text: String) {
        voice.stopSpeaking(at: .immediate)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        let plain = text.replacingOccurrences(of: "[*_`#]", with: "", options: .regularExpression)
        voice.speak(AVSpeechUtterance(string: plain))
    }

    func hush() { voice.stopSpeaking(at: .immediate) }
}

enum ScreenReader {
    static func text(in image: Data) async throws -> String {
        let found = try await RecognizeTextRequest().perform(on: image)
        return found.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
