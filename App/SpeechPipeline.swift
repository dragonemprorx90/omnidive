// Modified by the OmniDive project (2026) from DanielOu1208/stardive.
import AVFoundation
import SonioxSpeech
import Speech
import StardiveProtocol

/// Turns microphone buffers into utterances using Apple Speech.
///
/// An utterance ends when the voice has been silent for a moment (see `SpokenSentence`). Recognition is
/// started again after each one, and also when it ends by itself mid-sentence: the words so far are kept.
final class SpeechPipeline {
    enum Failure: Error, CustomStringConvertible {
        case microphoneDenied, speechDenied, recognizerUnavailable

        var description: String {
            switch self {
            case .microphoneDenied: "Microphone access was denied."
            case .speechDenied: "Speech recognition access was denied."
            case .recognizerUnavailable: "Speech recognition is not available for this language."
            }
        }
    }

    /// Called on the main queue with the transcript so far of the utterance in progress.
    var onPartial: ((String) -> Void)?
    /// Called on the main queue once per finished utterance.
    var onUtterance: ((String) -> Void)?

    /// Called on the main queue, after stopping, when recognition can't work: dictation is off, or the
    /// language needs a connection that isn't there.
    var onFailure: ((String) -> Void)?

    /// A long silence also ends in an error, but late. Only errors that come at once, one after another, count.
    struct FailureStreak {
        private var count = 0
        mutating func add(after seconds: TimeInterval) -> Bool {
            count = seconds < 1 ? count + 1 : 0
            return count >= 5
        }
        mutating func reset() { count = 0 }
    }

    /// Apple Speech and the user's own server listen for one language at a time.
    enum Language: String, CaseIterable {
        case english = "en-US", arabic = "ar-SA"
        static let setting = "appleSpeechLanguage"
        static var chosen: Language { UserDefaults.standard.string(forKey: setting).flatMap(Language.init) ?? .english }
        var title: String { self == .english ? "English" : "العربية" }
    }

    private let recognizer = SFSpeechRecognizer(
        locale: Locale(identifier: Language.chosen.rawValue))
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var meter = VoiceMeter()
    private var listening = false
    /// What was said between two recognitions, for the next one.
    private var held: [AVAudioPCMBuffer] = []

    // Main queue only.
    private var task: SFSpeechRecognitionTask?
    private var sentence = SpokenSentence()
    private var changed = Date()
    private var endpoint: Timer?
    private var running = false
    private var began = Date()
    /// A sentence that is over, waiting for the words the recogniser still owes.
    private var closing: (request: SFSpeechAudioBufferRecognitionRequest, timeout: Timer)?
    private static let longestClosing: TimeInterval = 1.2
    private var streak = FailureStreak()
    private(set) var onDevice = false
    /// The language on this iPhone doesn't work: Apple's servers get a try before giving up.
    private var localFailed = false
    private(set) var restarts = 0
    private(set) var lastError = ""

    var isAvailable: Bool { recognizer?.isAvailable == true }
    static var worksOffline: Bool { SFSpeechRecognizer(locale: Locale(identifier: Language.chosen.rawValue))?.supportsOnDeviceRecognition == true }

    static func requestPermissions() async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw Failure.microphoneDenied }
        var status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined {
            status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        }
        guard status == .authorized else { throw Failure.speechDenied }
    }

    func start() throws {
        guard !running else { return }
        guard let recognizer, recognizer.isAvailable else { throw Failure.recognizerUnavailable }

        running = true
        lock.withLock { listening = true }
        beginRecognition()
    }

    func stop() {
        guard running else { return }
        running = false
        endpoint?.invalidate()
        endpoint = nil
        closing?.timeout.invalidate()
        closing = nil
        endRecognition()
        lock.withLock {
            listening = false
            held = []
        }
        sentence = SpokenSentence()
    }

    // MARK: - Audio thread

    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        var level: Float = 0
        if let samples = buffer.floatChannelData?[0] {
            for index in 0..<Int(buffer.frameLength) { level += samples[index] * samples[index] }
            level = (level / Float(buffer.frameLength)).squareRoot()
        }
        lock.withLock {
            meter.add(level: level, seconds: Double(buffer.frameLength) / buffer.format.sampleRate)
            if let request {
                request.append(buffer)
            } else if listening {
                held = held.suffix(99) + [buffer]
            }
        }
    }

    // MARK: - Recognition (main queue)

    private func beginRecognition() {
        guard running, let recognizer else { return }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        onDevice = recognizer.supportsOnDeviceRecognition && !localFailed
        request.requiresOnDeviceRecognition = onDevice
        // Its name and those of apps, which would otherwise be written as commoner words.
        request.contextualStrings = ["Musa", "Hey Musa", "موسى", "Control Center"] + KnownApps.bundleIDs.keys.map(\.capitalized)

        lock.withLock {
            held.forEach(request.append)
            held = []
            self.request = request
        }

        began = Date()
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                self?.handle(result: result, error: error, for: request)
            }
        }
    }

    private func endRecognition() {
        lock.lock()
        let old = request
        request = nil
        lock.unlock()
        old?.endAudio()
        task?.cancel()
        task = nil
    }

    private func handle(result: SFSpeechRecognitionResult?, error: Error?, for request: SFSpeechAudioBufferRecognitionRequest) {
        lock.lock()
        let isCurrent = request === self.request
        lock.unlock()
        guard running else { return }
        if let closing, closing.request === request { return finishClosing(result: result, failed: error != nil) }
        guard isCurrent else { return }

        if let result {
            // The metadata comes with the last result of a part; the text may begin anew after it.
            if sentence.hear(result.bestTranscription.formattedString, closing: result.isFinal || result.speechRecognitionMetadata != nil) {
                streak.reset()
                changed = Date()
                onPartial?(sentence.text)
                watchForEnd()
            }
            if result.isFinal { return startOver() }
        }
        if let error {
            // Long silences end a task with an error; start a fresh one.
            lastError = (error as NSError).localizedDescription
            if streak.add(after: Date().timeIntervalSince(began)) {
                if onDevice {
                    localFailed = true
                    streak.reset()
                    return startOver(after: 0.3)
                }
                stop()
                onFailure?("Apple Speech isn’t working. Check your connection and that Dictation is on in Settings › General › Keyboard, or choose another voice input. (\(lastError))")
                return
            }
            startOver(after: 0.3)
        }
    }

    private func watchForEnd() {
        guard endpoint == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let quiet = self.lock.withLock { self.meter.quiet }
            if SpokenSentence.isOver(self.sentence.text, unchanged: Date().timeIntervalSince(self.changed), quiet: quiet) { self.finishUtterance() }
        }
        // Also while a list is being scrolled.
        RunLoop.main.add(timer, forMode: .common)
        endpoint = timer
    }

    /// The voice has stopped, but on a busy iPhone the recogniser runs behind it. It is told that the audio
    /// is over and gets a moment for the rest; what is said meanwhile waits for the next recognition.
    private func finishUtterance() {
        endpoint?.invalidate()
        endpoint = nil
        guard closing == nil, let last = lock.withLock({ defer { request = nil }; return request }) else { return }
        let timeout = Timer(timeInterval: Self.longestClosing, repeats: false) { [weak self] _ in self?.deliver() }
        RunLoop.main.add(timeout, forMode: .common)
        closing = (last, timeout)
        last.endAudio()
    }

    private func finishClosing(result: SFSpeechRecognitionResult?, failed: Bool) {
        if let result, sentence.hear(result.bestTranscription.formattedString, closing: result.isFinal) { onPartial?(sentence.text) }
        if failed || result?.isFinal == true { deliver() }
    }

    private func deliver() {
        guard closing != nil else { return }
        closing?.timeout.invalidate()
        closing = nil
        let text = sentence.text
        sentence = SpokenSentence()
        if !text.isEmpty { onUtterance?(text) }
        startOver()
    }

    /// Starts recognition again. A sentence in progress goes on.
    private func startOver(after delay: TimeInterval = 0) {
        sentence.startOver()
        endRecognition()
        restarts += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.running, self.task == nil else { return }
            self.beginRecognition()
        }
    }
}
