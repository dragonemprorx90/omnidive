// Modified by the OmniDive project (2026) from DanielOu1208/stardive.
import ActionModels
import AgentLoop
import AVFoundation
import Combine
import Foundation
import LiveControl
import RunnerClient
import SonioxSpeech
import StardiveProtocol
import UIKit

/// One voice session: microphone and speech in, actions on the phone, Dynamic Island out.
@MainActor
final class SessionController: ObservableObject {
    typealias Phase = StardiveActivityAttributes.Phase

    enum Failure: Error, CustomStringConvertible {
        case microphoneDenied
        case noModelKey
        case missingKey(String)

        var description: String {
            switch self {
            case .microphoneDenied: "Microphone access was denied."
            case .noModelKey: "Add your Claude API key in Settings, or an OpenRouter one."
            case .missingKey(let provider): "Missing \(provider) key. Add it in Settings or choose another model."
            }
        }
    }

    static let shared: SessionController = {
        preferFast()
        return SessionController()
    }()

    /// Once, on the update that brings them: speech on the iPhone itself, and Haiku in place of a bigger Claude model.
    static func preferFast(_ defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: "prefersFast") else { return }
        defaults.set(true, forKey: "prefersFast")
        if defaults.string(forKey: "voiceModel") == VoiceChoice.server.rawValue { defaults.set(VoiceChoice.apple.rawValue, forKey: "voiceModel") }
        if ActionChoice(rawValue: defaults.string(forKey: "actionModel") ?? "")?.claude != nil {
            defaults.set(ClaudeModel.haiku.catalogID, forKey: "actionModel")
        }
    }

    let actionCatalog = ActionCatalog()
    @Published var actionChoice = ActionChoice(rawValue: UserDefaults.standard.string(forKey: "actionModel") ?? "") ?? .automatic {
        didSet { UserDefaults.standard.set(actionChoice.rawValue, forKey: "actionModel") }
    }
    @Published var voiceChoice = VoiceChoice(rawValue: UserDefaults.standard.string(forKey: "voiceModel") ?? "") ?? .automatic {
        didSet { UserDefaults.standard.set(voiceChoice.rawValue, forKey: "voiceModel") }
    }
    @Published var skipActionCountdowns = UserDefaults.standard.bool(forKey: "skipActionCountdowns") {
        didSet { UserDefaults.standard.set(skipActionCountdowns, forKey: "skipActionCountdowns") }
    }
    @Published var speaksReplies = UserDefaults.standard.bool(forKey: "readsRepliesAloud") {
        didSet { UserDefaults.standard.set(speaksReplies, forKey: "readsRepliesAloud") }
    }
    /// The voice server's own voice instead of the iPhone's, which starts sooner.
    @Published var speaksWithServer = UserDefaults.standard.bool(forKey: "speaksWithServer") {
        didSet { UserDefaults.standard.set(speaksWithServer, forKey: "speaksWithServer") }
    }
    /// Whether a session starts out ignoring everything said without "Musa" first.
    @Published var onlyWhenCalled = UserDefaults.standard.bool(forKey: "onlyWhenCalled") {
        didSet { UserDefaults.standard.set(onlyWhenCalled, forKey: "onlyWhenCalled") }
    }
    /// How long a task that goes on, such as a game, may take, in minutes, and what it may cost, in dollars.
    @Published var ongoingMinutes = UserDefaults.standard.object(forKey: "ongoingMinutes") as? Int ?? 30 {
        didSet { UserDefaults.standard.set(ongoingMinutes, forKey: "ongoingMinutes") }
    }
    @Published var ongoingDollars = UserDefaults.standard.object(forKey: "ongoingDollars") as? Double ?? 1 {
        didSet { UserDefaults.standard.set(ongoingDollars, forKey: "ongoingDollars") }
    }
    @Published var eye = EyeStyle.named(UserDefaults.standard.string(forKey: "eye")) {
        didSet {
            guard eye != oldValue else { return }
            UserDefaults.standard.set(eye.id, forKey: "eye")
            UIApplication.shared.setAlternateIconName(eye.iconName) { [log] error in
                if let error { log.add("icon not changed: \(error.localizedDescription)") }
            }
        }
    }
    /// What OmniDive learned about the user, and the last requests, kept between sessions.
    let memory = LongMemory(file: .applicationSupportDirectory.appending(path: "memory.json"))
    @Published var learnsAboutMe = UserDefaults.standard.object(forKey: "learnsAboutMe") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(learnsAboutMe, forKey: "learnsAboutMe")
            memory.isLearning = learnsAboutMe
        }
    }
    let eyeScreen = EyeScreen()
    let liveAccount = LiveAccount()
    /// Who works in this session: the chosen one, or Claude in its place.
    @Published private(set) var engine = ActionChoice.automatic
    var isLive: Bool { live != nil }
    /// Who takes over when Live can't: the user's own key has to be there.
    var standIn: ActionChoice? {
        if SecretStore.get(.claude) != nil { return .model(ClaudeModel.haiku.catalogID) }
        return SecretStore.get(.openrouter) != nil ? .automatic : nil
    }
    let camera = Camera()
    @Published private(set) var isStarting = false
    @Published private(set) var isStopping = false
    @Published private(set) var isRunning = false
    var canConfigure: Bool { !isRunning && !isStarting && !isStopping }
    @Published private(set) var phase: Phase = .listening
    @Published private(set) var label = "Idle"
    @Published private(set) var heard = ""
    /// Seconds until a risky action goes ahead.
    @Published private(set) var countdown: Int?
    struct Line: Equatable, Codable {
        let text: String
        let isReply: Bool
    }
    /// What was said by either side, earlier sessions included.
    @Published private(set) var conversation: [Line] = [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(conversation.suffix(Self.keptLines)), forKey: "chat") }
    }
    private static let keptLines = 100
    /// Where this session starts in `conversation`.
    private var sessionStart = 0
    var utterances: [String] { conversation.dropFirst(sessionStart).filter { !$0.isReply }.map(\.text) }
    @Published private(set) var problem = "" {
        didSet { if !problem.isEmpty, problem != oldValue { Problems.add(problem) } }
    }
    @Published private(set) var level: Float = 0

    private let mic = MicCapture()
    private var speaker: ReplySpeaker?
    private var appleSpeech: SpeechPipeline?
    private var inputMonitor: AudioInputMonitor?
    private var speechTask: Task<Void, Never>?
    private var speechName = "off"
    private let island = IslandController()
    private var recognizer: (any SpeechRecognizing)?
    private var loop: AgentLoop?
    private var live: LiveEngine?
    private var liveSpeed = SpeedRun(engine: "Live")
    private var phone: RunnerClient?
    private var work: [Task<Void, Never>] = []
    private var meter: Timer?
    private var startup: Task<Void, Error>?
    private var startedAt: Date?
    private var modelName = ""
    private var lastTask: TaskMetrics?
    private var log = SessionLog()
    private var ears = Ears()
    /// Set once words of the sentence being spoken went to the loop, which then waits for its end:
    /// whether a task was already running before them.
    private var busyBeforePartial: Bool?
    /// The words of a sentence still being spoken. They stay on screen while the first ones are already acted on.
    private var hearing: String?

    private init() {
        memory.isLearning = learnsAboutMe
        if let chat = UserDefaults.standard.data(forKey: "chat"), let lines = try? JSONDecoder().decode([Line].self, from: chat) {
            conversation = lines
        }
        sessionStart = conversation.count
        NotificationCenter.default.addObserver(forName: .stardiveStopRequested, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.stop() }
        }
        NotificationCenter.default.addObserver(forName: .stardiveCancelRequested, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.cancelConfirmation() }
        }
        NotificationCenter.default.addObserver(forName: .stardiveCameraRequested, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRunning, !self.isLive else { return }
                await self.camera.start()
            }
        }
    }

    // MARK: - Lifecycle

    /// Empties the chat and what a follow-up question could lean on. What OmniDive learned stays.
    func clearChat() {
        guard canConfigure else { return }
        conversation = []
        sessionStart = 0
        memory.clearRecent()
    }

    func settingsDidChange() {
        if canConfigure { problem = "" }
    }

    /// `listening: false` starts a test session: the microphone runs only to keep the app alive
    /// in the background, and nothing it picks up is recognised or sent anywhere.
    /// `typed`: the first command is text, which only the ordinary models take.
    func start(listening: Bool = true, typed: Bool = false) async {
        guard canConfigure else { return }
        isStarting = true
        defer {
            startup = nil
            isStarting = false
        }
        problem = ""
        conversation = conversation.suffix(Self.keptLines)
        sessionStart = conversation.count
        camera.problem = ""
        lastTask = nil
        ears = Ears(onlyWhenCalled: onlyWhenCalled)
        busyBeforePartial = nil
        hearing = nil
        log.add("session started")
        phase = .thinking
        label = "Starting"
        heard = ""
        eyeScreen.start(eye: eye)
        engine = actionChoice == .live && (typed || !listening) ? standIn ?? .live : actionChoice
        let startup = Task {
            if engine == .live { return try await startLive() }
            if listening, speaksReplies {
                speaker = ReplySpeaker(server: speaksWithServer ? voiceServer : nil, mic: mic) { [log] in log.add($0) }
            }
            let model = try makeModel()
            if listening { try prepareSpeech() }
            // Each step says what it waits for, so a start that hangs shows where.
            show(.thinking, "Starting", heard: "Waiting for the microphone permission.")
            guard await AVAudioApplication.requestRecordPermission() else { throw Failure.microphoneDenied }
            try Task.checkCancellation()
            show(.thinking, "Starting", heard: "Connecting to the runner.")
            await island.start(.init(phase: .thinking, label: "Starting", heard: "", theme: eye.theme, eye: eye.id))
            try Task.checkCancellation()
            let phone = try await connectRunner()
            try Task.checkCancellation()
            keep(phone)
            try await startLoop(phone, model: model, listening: listening)
        }
        self.startup = startup
        do {
            try await startup.value
            if startup.isCancelled { throw CancellationError() }
        } catch {
            if !startup.isCancelled { problem = describe(error) }
            await teardown()
            await island.end()
            label = "Idle"
            return
        }

        isRunning = true
        // A locked phone can't be controlled. This only counts while OmniDive is in front.
        UIApplication.shared.isIdleTimerDisabled = true
        if live == nil { monitorInput(listening: listening) }
        startedAt = .now
        if !island.lastError.isEmpty { problem = island.lastError }
        meter = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isRunning else { return }
                var stats = self.mic.stats
                if let live = self.live {
                    stats = (Int(live.call.recorded), live.call.level)
                    live.hears(stats.level, countingDown: self.phase == .confirming)
                }
                self.inputMonitor?.check(buffers: stats.buffers)
                self.speaker?.check(level: stats.level)
                self.eyeScreen.level = stats.level
                if self.inputMonitor?.paused == false, self.level != stats.level {
                    self.level = stats.level
                }
            }
        }
    }

    private func keep(_ phone: RunnerClient) {
        self.phone = phone
        island.onDrop = { Task { await phone.topIsCovered() } }
    }

    private func startLoop(_ phone: RunnerClient, model: any ActionModel, listening: Bool) async throws {
        var config = AgentLoopConfig()
        if skipActionCountdowns { config.confirmationSeconds = 0 }
        config.memory = memory
        config.ongoingTime = Double(ongoingMinutes) * 60
        config.ongoingBudget = ongoingDollars
        config.spent = { Spending().total(.month) }
        let loop = AgentLoop(phone: LoggedPhone(phone: phone, log: log, camera: camera), model: model, config: config)
        self.loop = loop
        modelName = model.name
        show(.thinking, "Starting", heard: "Turning on the microphone.")
        if listening {
            try await startListening(loop: loop)
        } else {
            try mic.start()
            log.add("test session: speech is not recognised")
        }
        follow(loop)
    }

    // MARK: - Live

    /// Starts the live call. When it can't, and there is a key for it, an ordinary session starts instead.
    private func startLive() async throws {
        show(.thinking, "Starting", heard: "Waiting for the microphone permission.")
        guard await AVAudioApplication.requestRecordPermission() else { throw Failure.microphoneDenied }
        try Task.checkCancellation()
        show(.thinking, "Starting", heard: "Connecting to the runner.")
        await island.start(.init(phase: .thinking, label: "Starting", heard: "", theme: eye.theme, eye: eye.id))
        let phone = try await connectRunner()
        try Task.checkCancellation()
        keep(phone)
        show(.thinking, "Starting", heard: "Calling ChatGPT.")
        let engine: LiveEngine
        do {
            engine = try await LiveEngine(phone: phone, log: log, account: liveAccount, memory: memory, confirmationSeconds: skipActionCountdowns ? 0 : 3)
            guard !Task.isCancelled else {
                await engine.end()
                throw CancellationError()
            }
            do { try engine.listen() } catch {
                await engine.end()
                throw error
            }
        } catch {
            try Task.checkCancellation()
            guard standIn != nil else { throw error }
            return try await takeOver(from: describe(error))
        }
        live = engine
        modelName = "live"
        speechName = "live"
        liveSpeed = SpeedRun(engine: "Live")
        monitorLiveInput(engine)
        work.append(Task { [weak self] in
            for await status in engine.session.statuses {
                guard !Task.isCancelled else { break }
                self?.apply(status)
            }
        })
        work.append(Task { [weak self] in
            for await timing in engine.session.timings { self?.note(timing) }
        })
        // Not among `work`: ending the call is what cancels that.
        Task { [weak self] in
            let end = await engine.session.run()
            await self?.liveEnded(end, engine)
        }
    }

    private func note(_ timing: LiveTiming) {
        // The first one has nothing to count its thinking from.
        if let thought = timing.thought { liveSpeed.add(thinking: thought, looking: timing.queued + (timing.shown ?? 0), touching: timing.touched) }
        SpeedLog().keep(liveSpeed)
        log.add(String(format: "live %@: thought %.2f s, queued %.2f, touched %.2f, shown %.2f", timing.kind, timing.thought ?? 0, timing.queued, timing.touched, timing.shown ?? 0))
    }

    private func liveEnded(_ end: LiveEnd, _ engine: LiveEngine) async {
        guard live === engine else { return }
        log.add("live ended: \(end)")
        switch end {
        case .stopped, .hungUp:
            await stop()
        case .idle:
            conversation.append(Line(text: "I ended the live call: nothing was asked for 15 minutes.", isReply: true))
            await stop()
        case .blocked:
            // Nobody else is asked to do what OpenAI's check refused.
            problem = "ChatGPT’s safety check stopped this action."
            await stop()
        case .lost(let why):
            guard standIn != nil, isRunning else {
                problem = why
                return await stop()
            }
            live = nil
            inputMonitor?.stop()
            inputMonitor = nil
            await engine.end()
            guard isRunning else { return }
            do {
                try await takeOver(from: why)
                // Stopped meanwhile: what was just started has to go too, the microphone first of all.
                guard isRunning else { return await teardown() }
                monitorInput(listening: true)
            } catch {
                problem = "\(why) \(describe(error))"
                await stop()
            }
        }
    }

    /// Goes on with Claude in the same session. The audio session stays, because an app in the background can't get a new one.
    private func takeOver(from why: String) async throws {
        guard let standIn, let phone else { throw Failure.noModelKey }
        engine = standIn
        Problems.add("Live: \(why)")
        log.add("the stand-in takes over: \(why)")
        if speaksReplies { speaker = ReplySpeaker(server: speaksWithServer ? voiceServer : nil, mic: mic) { [log] in log.add($0) } }
        let model = try makeModel()
        try prepareSpeech()
        try await startLoop(phone, model: model, listening: true)
        conversation.append(Line(text: "Live isn’t available: \(why) Claude carries on.", isReply: true))
        show(.listening, listeningLabel, heard: "Live isn’t available. Claude carries on.")
    }

    private func monitorLiveInput(_ engine: LiveEngine) {
        inputMonitor = AudioInputMonitor(engine: { nil }, needsRestart: { false }, pause: { [weak self] in
            engine.pause()
            self?.level = 0
            self?.show(.thinking, "Mic paused", heard: "Waiting for microphone input.")
        }, resume: { [weak self] in
            guard self?.live === engine else { throw CancellationError() }
            try engine.listen()
            self?.show(.listening, "Listening", heard: "")
        }, fail: { [weak self] message in
            guard self?.live === engine else { return }
            self?.problem = message
            Task { await self?.stop() }
        })
    }

    /// Turns OmniDive on or off from outside the app. Only an app in front may start the microphone,
    /// so the runner brings OmniDive there first; turning off opens nothing.
    func toggle() async throws {
        if isRunning || isStarting { return await stop() }
        guard canConfigure else { return }
        try await comeForward()
        await start()
    }

    /// Starts from the Talk widget. The link can arrive a moment before the app is in front, and only then may it record.
    func talk() async {
        for _ in 0..<30 where UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(100)) }
        await start()
    }

    /// Runs a command from Shortcuts, in the running session or a new one.
    func ask(_ command: String) async throws {
        if isRunning {
            guard live == nil else { throw ToggleFailure.failed("Live only takes spoken commands. Say it, or stop the session first.") }
            return await inject(utterance: command)
        }
        guard canConfigure else { throw ToggleFailure.busy }
        try await comeForward()
        await start(with: command)
        if !isRunning, !problem.isEmpty { throw ToggleFailure.failed(problem) }
    }

    /// Has the runner bring OmniDive to the front when it isn’t there.
    private func comeForward() async throws {
        if UIApplication.shared.applicationState != .active {
            guard let stored = SecretStore.get(.runner),
                  let credentials = try? JSONDecoder().decode(RunnerCredentials.self, from: Data(stored.utf8)) else {
                throw ToggleFailure.notPaired
            }
            try await bringToFront(RunnerClient(credentials: credentials))
        }
    }

    enum ToggleFailure: Error, CustomLocalizedStringResourceConvertible {
        case notPaired, noRunner, busy, failed(String)
        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .notPaired: "Open OmniDive and tap Talk once first."
            case .noRunner: "The runner isn’t answering. Open the runner app, then try again."
            case .busy: "OmniDive is just starting or stopping. Try again in a moment."
            case .failed(let problem): "\(problem)"
            }
        }
    }

    func stop() async {
        if let startup {
            startup.cancel()
            await recognizer?.stop()
            return
        }
        guard isRunning else { return }
        isStopping = true
        defer { isStopping = false }
        isRunning = false
        await teardown()
        level = 0
        label = "Idle"
        countdown = nil
        await island.end()
    }

    private func teardown() async {
        UIApplication.shared.isIdleTimerDisabled = false
        eyeScreen.stop()
        camera.stop()
        meter?.invalidate()
        meter = nil
        inputMonitor?.stop()
        inputMonitor = nil
        work.forEach { $0.cancel() }
        work = []
        let recognizer = detachInput()
        speaker = nil
        speechName = "off"
        let previous = loop, call = live
        loop = nil
        live = nil
        phone = nil
        await call?.end()
        if call != nil { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        await previous?.stop()
        await recognizer?.stop()
    }

    private func detachInput(restarting: Bool = false) -> (any SpeechRecognizing)? {
        speechTask?.cancel()
        speechTask = nil
        speaker?.interrupt()
        mic.stop(restarting: restarting)
        appleSpeech?.stop()
        appleSpeech = nil
        hearing = nil
        let previous = recognizer
        recognizer = nil
        return previous
    }

    private func monitorInput(listening: Bool) {
        inputMonitor = AudioInputMonitor(engine: { [weak self] in self?.mic.engine }, needsRestart: { [weak self] in
            self?.mic.needsRestart ?? false
        }, pause: { [weak self] in
            guard let self, let loop = self.loop else { return }
            // Never join the start of a command from the old route to speech after the gap.
            let previous = self.detachInput(restarting: true)
            self.level = 0
            self.show(.thinking, "Mic paused", heard: "Waiting for microphone input.")
            Task {
                await loop.stop()
                await previous?.stop()
            }
        }, resume: { [weak self] in
            guard let self, self.isRunning, let loop = self.loop else { throw CancellationError() }
            do {
                if listening {
                    try self.prepareSpeech()
                    try await self.startListening(loop: loop)
                } else {
                    try self.mic.start()
                }
            } catch {
                // The next try starts clean. After a stop, a new session's parts are not ours to touch.
                if self.loop === loop, !Task.isCancelled { await self.detachInput(restarting: true)?.stop() }
                throw error
            }
            self.show(.listening, listeningLabel, heard: "")
        }, fail: { [weak self] message in
            guard let self, let loop = self.loop else { return }
            self.problem = message
            Task { [weak self] in
                guard self?.loop === loop else { return }
                await self?.stop()
            }
        })
    }

    // MARK: - Parts

    private static let guide = PhoneGuide(file: Bundle.main.url(forResource: "ios18", withExtension: "json"))

    /// Only Automatic may send a request to a different model after a failure.
    private func makeModel() throws -> any ActionModel {
        let log = log
        let style = (speaker == nil ? "" : ActionPrompt.spokenStyle)
            + (learnsAboutMe ? ActionPrompt.memory : "")
        func logged(_ model: ChatCompletionsActionModel) -> LoggedActionModel {
            var configuration = model.configuration
            configuration.replyStyle = style
            configuration.guide = Self.guide
            return LoggedActionModel(model: ChatCompletionsActionModel(configuration), log: log)
        }
        let primary: (any ActionModel)?
        let secondary: (any ActionModel)?
        if let claude = engine.claude {
            guard let key = SecretStore.get(.claude) else { throw Failure.missingKey("Claude") }
            primary = RetryingActionModel(logged(.claude(claude, apiKey: key, effort: actionCatalog.effort(for: engine))), retriesOutages: true)
            secondary = nil
        } else if let openRouter = SecretStore.get(.openrouter) {
            let models = actionCatalog.actionModels(for: engine, apiKey: openRouter)
            primary = RetryingActionModel(logged(models.primary))
            secondary = models.fallback.map(logged)
        } else {
            guard engine == .automatic else { throw Failure.missingKey("OpenRouter") }
            primary = SecretStore.get(.cerebras).map { RetryingActionModel(logged(.inkling(apiKey: $0))) }
            secondary = SecretStore.get(.gmi).map { logged(.terra(apiKey: $0)) }
        }
        switch (primary, secondary) {
        case let (primary?, secondary?): return FallbackActionModel(primary: primary, secondary: secondary)
        case let (model?, nil), let (nil, model?): return model
        case (nil, nil): throw Failure.noModelKey
        }
    }

    /// Uses the stored pairing with the on-phone runner, or asks the user to approve a new one.
    private func connectRunner() async throws -> RunnerClient {
        if let stored = SecretStore.get(.runner),
           let credentials = try? JSONDecoder().decode(RunnerCredentials.self, from: Data(stored.utf8)) {
            let client = RunnerClient(credentials: credentials)
            do {
                try await client.ready()
                return client
            } catch RunnerError.unauthorized {
                // The runner no longer knows this key; pair again below.
                SecretStore.remove(.runner)
            }
        }
        show(.confirming, "Pairing", heard: "Allow the pairing request notification from the runner.")
        let client = RunnerClient(credentials: nil)
        let credentials = try await client.pair(clientName: "OmniDive")
        SecretStore.set(String(decoding: try JSONEncoder().encode(credentials), as: UTF8.self), for: .runner)
        show(.thinking, "Starting", heard: "")
        return client
    }

    private var voiceServer: VoiceServer? { SecretStore.get(.voiceServer).flatMap(VoiceServer.init(link:)) }

    private func prepareSpeech() throws {
        switch voiceChoice {
        case .automatic, .soniox:
            if let key = SecretStore.get(.soniox) {
                recognizer = SonioxSpeechRecognizer(apiKey: key, languageHints: ["en", "ar"])
                speechName = "soniox"
            } else if voiceChoice == .soniox {
                throw Failure.missingKey("Soniox")
            } else {
                speechName = "apple"
            }
        case .apple:
            speechName = "apple"
        case .server:
            guard var server = voiceServer else {
                throw Failure.missingKey("voice server")
            }
            server.language = String(SpeechPipeline.Language.chosen.rawValue.prefix(2))
            recognizer = OpenRouterSpeechRecognizer(server: server)
            speechName = "server"
        case .openRouter(let model):
            guard let key = SecretStore.get(.openrouter) else { throw Failure.missingKey("OpenRouter") }
            recognizer = OpenRouterSpeechRecognizer(apiKey: key, model: model)
            speechName = model.rawValue
        }
    }

    private func startListening(loop: AgentLoop) async throws {
        guard let recognizer else {
            try await SpeechPipeline.requestPermissions()
            try Task.checkCancellation()
            let appleSpeech = SpeechPipeline()
            self.appleSpeech = appleSpeech
            appleSpeech.onPartial = { [weak self, weak appleSpeech] text in
                Task { @MainActor in
                    guard let appleSpeech, self?.appleSpeech === appleSpeech else { return }
                    await self?.receive(.partial(text), from: loop)
                }
            }
            appleSpeech.onUtterance = { [weak self, weak appleSpeech] text in
                Task { @MainActor in
                    guard let appleSpeech, self?.appleSpeech === appleSpeech else { return }
                    await self?.receive(.utterance(text), from: loop)
                }
            }
            appleSpeech.onFailure = { [weak self, weak appleSpeech] reason in
                Task { @MainActor in
                    guard let appleSpeech, self?.appleSpeech === appleSpeech else { return }
                    await self?.receive(.failed(reason), from: loop)
                }
            }
            // Just after a change of voice input it can say no for a moment.
            for _ in 0..<20 where !appleSpeech.isAvailable { try await Task.sleep(for: .milliseconds(100)) }
            try mic.start(.native(appleSpeech.append), speaks: speaker != nil)
            try appleSpeech.start()
            return
        }
        try await recognizer.start(sampleRate: MicCapture.outputSampleRate)
        try Task.checkCancellation()
        speechTask = Task { [weak self] in
            for await event in recognizer.events {
                guard !Task.isCancelled else { break }
                await self?.receive(event, from: loop)
            }
        }
        try mic.start(.pcm16 { audio in recognizer.append(pcm16: audio) }, speaks: speaker != nil)
    }

    private func follow(_ loop: AgentLoop) {
        if let voiceServer, voiceChoice == .server || (speaker != nil && speaksWithServer) {
            work.append(Task {
                while !Task.isCancelled {
                    await voiceServer.wake()
                    try? await Task.sleep(for: .seconds(120))
                }
            })
        }
        work.append(Task { [weak self] in
            for await status in loop.statuses {
                guard !Task.isCancelled else { break }
                self?.apply(status)
            }
        })
        work.append(Task { [weak self] in
            for await metrics in loop.metrics {
                guard !Task.isCancelled else { break }
                self?.lastTask = metrics
                if let self {
                    let phone = self.log.takeTimes()
                    var run = SpeedRun(engine: self.engineName)
                    run.add(thinking: metrics.modelTimings.reduce(0) { $0 + $1.totalMs } / 1000, looking: phone.looking, touching: phone.touching, steps: metrics.actions)
                    run.waited = max(0, metrics.totalTime)
                    run.calls = phone.calls
                    if metrics.outcome == .done { SpeedLog().keep(run) }
                }
                let early = metrics.startedEarlyBy > 0
                    ? String(format: ", started %.2f s before the sentence ended (%d early calls)", metrics.startedEarlyBy, metrics.earlyModelCalls)
                    : ""
                self?.log.add("task \(metrics.outcome): \(metrics.actions) actions, \(metrics.modelCalls) model calls, \(String(format: "%.2f", metrics.totalTime)) s after the sentence\(early)")
            }
        })
    }

    private var engineName: String {
        engine == .live ? "Live" : engine == .automatic ? "Automatic" : actionCatalog.model(engine.primaryID).name
    }

    // MARK: - Events

    private func receive(_ event: SpeechEvent, from loop: AgentLoop) async {
        guard self.loop === loop else { return }
        switch event {
        case .partial(let heard):
            guard let clean = own(heard), let text = ears.hear(partial: clean, at: .now) else { return }
            speaker?.interrupt()
            camera.problem = ""
            hearing = Self.latest(text)
            if phase == .listening || phase == .done || phase == .error {
                show(.listening, "Listening", heard: Self.latest(text))
            } else if phase != .confirming {
                show(phase, label, heard: Self.latest(text))
            }
            island.drop()
            if CameraCommand(utterance: text, inFront: isInFront) == nil {
                if busyBeforePartial == nil { busyBeforePartial = phase != .listening }
                await loop.handle(partial: text)
            }
        case .utterance(let heard):
            hearing = nil
            guard let text = own(heard) else { return }
            await take(text, on: loop)
        case .tooLong:
            log.add("dropped a recording longer than 30 s")
            await lose(loop)
            if phase == .listening { show(.listening, "Say it again", heard: "I heard 30 seconds without a pause. Try a shorter command, or a quieter place.") }
        case .missed(let reason):
            log.add("missed a sentence: \(reason)")
            Problems.add("Voice: \(reason)")
            await lose(loop)
            if phase == .listening { show(.listening, "Say it again", heard: "I missed that. \(reason)") }
            island.drop()
        case .failed(let reason):
            log.add("speech failed: \(reason)")
            problem = reason
            await stop()
        }
    }

    /// The end of a long sentence: the card has two lines, and the newest words show that it still listens.
    private static func latest(_ text: String) -> String {
        guard text.count > 75, let space = text.suffix(72).firstIndex(of: " ") else { return text }
        return "…" + text[text.index(after: space)...]
    }

    /// A task may have started from the first words of a sentence whose rest will never come.
    private func lose(_ loop: AgentLoop) async {
        hearing = nil
        guard busyBeforePartial != nil else { return }
        busyBeforePartial = nil
        await loop.stop()
    }

    /// Acts on a finished sentence, if it is meant for OmniDive.
    private func take(_ spoken: String, on loop: AgentLoop) async {
        let busyBefore = busyBeforePartial
        busyBeforePartial = nil
        let heard = ears.hear(spoken, at: .now, busy: busyBefore ?? (phase != .listening))
        if heard == .ignored { return log.add("ignored: said without Musa") }
        speaker?.interrupt()
        // Speech that gives no words until the sentence is over.
        if busyBefore == nil { island.drop() }
        log.add("heard: \(spoken)")
        switch heard {
        case .act(let text):
            await carryOut(text, on: loop)
        case .ignored:
            break
        case .called:
            if phase == .listening { show(.listening, "Yes?", heard: "I’m listening.") }
        case .nowIgnoring:
            tell("I’ll ignore everything until you say Musa.", about: spoken)
            // The loop is waiting for the end of this sentence; the task goes on after it.
            if busyBefore != nil { await loop.handle(utterance: spoken) }
        case .nowListening:
            tell("I’m listening to everything again.", about: spoken)
        }
    }

    /// Answers without the model.
    private func tell(_ answer: String, about spoken: String) {
        conversation.append(Line(text: spoken, isReply: false))
        conversation.append(Line(text: answer, isReply: true))
        speaker?.say(answer)
        if phase == .listening { show(.listening, listeningLabel, heard: answer) }
    }

    private var listeningLabel: String { ears.onlyWhenCalled ? "Say “Musa”" : "Listening" }

    private func carryOut(_ text: String, on loop: AgentLoop) async {
        camera.problem = ""
        conversation.append(Line(text: text, isReply: false))
        if let command = CameraCommand(utterance: text, inFront: isInFront) {
            // Its first words may have started a turn.
            if phase != .listening { await loop.stop() }
            await look(command)
        } else {
            await loop.handle(utterance: text)
        }
    }

    private var isInFront: Bool { UIApplication.shared.applicationState == .active }

    /// Starts a session with a command the user kept, as if it had been spoken.
    func start(with command: String) async {
        await start(typed: true)
        await inject(utterance: command)
    }

    /// Turns the camera on or off by voice. iOS only lets an app in front start it.
    private func look(_ command: CameraCommand) async {
        show(.listening, listeningLabel, heard: "")
        guard command == .on else { return camera.stop() }
        if UIApplication.shared.applicationState != .active, let phone {
            do {
                try await bringToFront(phone)
            } catch {
                Problems.add("Camera: OmniDive could not come to the front. \(describe(error))")
                return show(.listening, "Listening", heard: "Open OmniDive to turn the camera on.")
            }
        }
        guard isRunning else { return }
        await camera.start()
    }

    private func bringToFront(_ runner: RunnerClient) async throws {
        do {
            _ = try await runner.call("activate_app", ["bundle_id": .string(Bundle.main.bundleIdentifier ?? "")], timeout: 10)
        } catch {
            throw ToggleFailure.noRunner
        }
        for _ in 0..<50 where UIApplication.shared.applicationState != .active { try await Task.sleep(for: .milliseconds(100)) }
        guard UIApplication.shared.applicationState == .active else { throw ToggleFailure.noRunner }
    }

    /// What the user said, or nil when the microphone only heard a spoken reply.
    private func own(_ heard: String) -> String? {
        guard let speaker else { return heard }
        guard let text = speaker.clean(heard) else {
            log.add("ignored its own voice")
            return nil
        }
        return text
    }

    /// Sends text through the loop as if it had been spoken.
    func inject(utterance text: String) async {
        guard let loop, !text.isEmpty else { return }
        log.add("injected: \(text)")
        await carryOut(text, on: loop)
    }

    /// Sends an unfinished transcript through the loop as if the user were still speaking. For tests.
    func inject(partial text: String) async {
        guard let loop, !text.isEmpty else { return }
        if phase == .listening { show(.listening, "Listening", heard: text) }
        await loop.handle(partial: text)
    }

    /// What the session sees on the phone right now: the numbered element list the model would
    /// get, and how long the read took. For tests.
    func look() async -> [String: Any] {
        guard let phone else { return ["error": "no session is running"] }
        let began = Date()
        do {
            let seen = try await phone.observe(includeImage: true)
            return [
                "took_ms": Int(Date().timeIntervalSince(began) * 1000),
                "app": seen.appBundleID,
                "size": [seen.width, seen.height],
                "image_bytes": seen.jpeg?.count ?? 0,
                "elements": seen.elements.map { "\($0.index) \($0.kind) \"\($0.label)\" at \(Int($0.x + $0.width / 2)),\(Int($0.y + $0.height / 2))" },
            ]
        } catch {
            return ["error": String(describing: error)]
        }
    }

    /// Whether the iPhone could still take background sound out before OmniDive hears it. Only the user may turn that on.
    var canIsolateVoice: Bool { isRunning && mic.cancelsEcho && AVCaptureDevice.preferredMicrophoneMode != .voiceIsolation }

    func cancelConfirmation() async {
        await loop?.cancelPendingConfirmation()
        await live?.session.cancelPendingConfirmation()
    }

    private func apply(_ status: AgentStatus) {
        guard inputMonitor?.paused != true else { return }
        let phase = Phase(rawValue: status.phase.rawValue) ?? .listening
        if status.isReply {
            speaker?.say(status.detail)
            // A finished task repeats its answer.
            let line = Line(text: status.detail, isReply: true)
            if !line.text.isEmpty, conversation.last != line { conversation.append(line) }
        }
        if status.phase == .error { Problems.add("\(status.label): \(status.detail)") }
        if let note = status.memoryNote { conversation.append(Line(text: note, isReply: true)) }
        if status.phase == .done || status.phase == .error, ears.taskEnded() { log.add("listening to everything again") }
        // The last answer stays readable until the user speaks again.
        let detail = hearing != nil && !status.isReply && phase != .confirming ? hearing! : status.detail.isEmpty ? (conversation.last?.text ?? "") : status.detail
        show(phase, phase == .listening ? listeningLabel : status.label, heard: detail, countdown: status.countdown.map { Int($0.rounded(.up)) })
        // An answer in the middle of a long task; the last one comes down by itself.
        if status.isReply, phase == .acting { island.drop() }
    }

    private func show(_ phase: Phase, _ label: String, heard: String, countdown: Int? = nil) {
        self.phase = phase
        eyeScreen.phase = phase
        self.countdown = countdown
        self.label = label
        self.heard = heard
        island.set(.init(phase: phase, label: label, heard: heard, countdown: countdown, theme: eye.theme, eye: eye.id))
    }

    private func describe(_ error: Error) -> String {
        if case RunnerError.unreachable? = error as? RunnerError { return "The runner isn’t answering. Open the runner app, then try again." }
        if case RunnerError.timeout? = error as? RunnerError { return "The runner is frozen. Close the runner app, open it again, then tap Talk." }
        return (error as? LocalizedError)?.errorDescription ?? "\(error)"
    }

    /// What would keep a session from working, checked before the user taps Talk. Changes nothing.
    func setupProblems() async -> [String] {
        var found: [String] = []
        if actionChoice == .live {
            if !liveAccount.signedIn { found.append("Sign in to ChatGPT in Settings to use Live." + (standIn == nil ? "" : " Until then Claude works in its place.")) }
        } else {
            engine = actionChoice
            do { _ = try makeModel() } catch { found.append(describe(error)) }
        }
        async let runner = runnerProblem()
        async let voice = voiceProblem()
        for problem in await [voice, runner] { if let problem { found.append(problem) } }
        return found
    }

    private func runnerProblem() async -> String? {
        guard let stored = SecretStore.get(.runner),
              let credentials = try? JSONDecoder().decode(RunnerCredentials.self, from: Data(stored.utf8)) else {
            return "The runner isn’t paired yet. Open the runner app, tap Talk here, then allow its notification."
        }
        do {
            _ = try await RunnerClient(credentials: credentials).call("device_info", timeout: 5)
            return nil
        } catch RunnerError.unauthorized {
            return "The runner needs pairing again. Tap Talk, then allow its notification."
        } catch {
            return "The runner isn’t answering. Open the runner app."
        }
    }

    private func voiceProblem() async -> String? {
        let listens = voiceChoice == .server && actionChoice != .live
        guard let link = SecretStore.get(.voiceServer) else {
            return listens ? "Add your voice server’s link in Settings, or choose another voice input." : nil
        }
        guard listens || (speaksReplies && speaksWithServer) else { return nil }
        switch await KeyProvider.voiceServer.check(key: link) {
        case .accepted, .limited: return nil
        case .rejected: return "Your voice server refused the key. Paste its link again in Settings."
        case .unavailable, .offline: return "Your voice server isn’t answering. Check your internet and that the server is on. If its link starts with http://, turn on Tailscale."
        }
    }

    // MARK: - Status

    var recentTaps: [String] { log.recentTaps }

    func clearTaps() { log.clearTaps() }

    /// A snapshot for the debug server and for tests.
    func status() -> [String: Any] {
        let audio = mic.stats
        var result: [String: Any] = [
            "running": isRunning,
            "phase": phase.rawValue,
            "label": label,
            "heard": heard,
            "utterances": utterances,
            "problem": problem,
            "audio_buffers": audio.buffers,
            "audio_level": audio.level,
            "model": modelName,
            "speech": speechName,
            "island_showing": island.isShowing,
            "island_updates": island.updatesSent,
            "island_error": island.lastError,
            "uptime_s": startedAt.map { Date.now.timeIntervalSince($0) } ?? 0,
            "app_state": AppState.current,
            "secrets": SecretStore.present,
            "log": log.recent,
        ]
        if let task = lastTask {
            result["last_task"] = [
                "instruction": task.instruction,
                "outcome": "\(task.outcome)",
                "first_action_emitted_s": task.firstActionEmittedAfter ?? -1,
                "first_action_performed_s": task.firstActionPerformedAfter ?? -1,
                "model_calls": task.modelCalls,
                "early_model_calls": task.earlyModelCalls,
                "started_early_by_s": task.startedEarlyBy,
                "actions": task.actions,
                "total_s": task.totalTime,
                "model_first_action_ms": task.modelTimings.map(\.firstActionMs),
                "model_first_token_ms": task.modelTimings.map(\.firstTokenMs),
            ] as [String: Any]
        }
        return result
    }
}
