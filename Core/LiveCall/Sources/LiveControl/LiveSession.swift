// Part of OmniDive (2026). The message format, the waiting for a fresh picture after each touch and the
// refusal of commands decided from an older one follow Skydive for iOS (JuanQuenga/skydive-ios,
// Apache-2.0), Examples/CellUseDemo/GlideLive.swift.
import AgentLoop
import Foundation
import StardiveProtocol

/// The open connection to the live model.
public protocol LiveLine: AnyObject, Sendable {
    /// What the model's side sends. Ends when the connection does. Read by one consumer.
    var messages: AsyncStream<Data> { get }
    func send(_ message: Data) -> Bool
    func show(_ picture: LivePicture)
}

public enum LiveEnd: Equatable, Sendable {
    /// The user or the app ended it.
    case stopped
    /// The user asked the model to end the call.
    case hungUp
    /// OpenAI's own check refused the action. Nothing may carry it out another way.
    case blocked
    /// Nobody asked for anything for a long time. The screen and microphone should not go out for nothing.
    case idle
    /// The connection, the service or the phone gave up; the text says which.
    case lost(String)
}

/// How long one touch took, for the speed report. Seconds; nothing about its content.
public struct LiveTiming: Equatable, Sendable {
    public var kind: String
    /// From the picture the model was shown until its command came.
    public var thought: Double?
    /// Waiting for an earlier command or a safety check.
    public var queued: Double
    public var touched: Double
    /// From the touch until the model was shown the result.
    public var shown: Double?
}

/// Lets a live model see and use the phone: pictures go out all the time, commands come in, and each
/// is carried out by the phone and answered once its result has been shown.
public actor LiveSession {
    /// Read by one consumer, like `AgentLoop.statuses`.
    public nonisolated let statuses: AsyncStream<AgentStatus>
    public nonisolated let timings: AsyncStream<LiveTiming>

    private let phone: any LivePhone
    private let line: any LiveLine
    private let darkroom: LiveDarkroom
    private let memory: LongMemory
    private let confirmationSeconds: Int
    /// Whether the assistant's own app covers the screen. It has nothing for the model to touch.
    private let isInFront: @Sendable () async -> Bool
    private let statusOutput: AsyncStream<AgentStatus>.Continuation
    private let timingOutput: AsyncStream<LiveTiming>.Continuation

    private var cursor: LiveCursor
    private var receipts: [String: [String: Any]] = [:]
    private let origin = LiveSession.now()
    private var end: LiveEnd?
    private var isPaused = false
    private var isChecking = false
    private var isTouching = false
    private var countdown: Bool?
    private var statusRound = 0

    // What the model has been shown.
    private var latest: LivePicture?
    private var shown: LivePicture?
    private var shownAt = 0.0
    private var still = 0
    /// Set by a touch until a picture of its result was shown.
    private var pending: (since: Double, atLeast: Double)?
    private var resultShownAt = 0.0
    /// What still holds of the picture the latest commands were decided from.
    private var trust = ScreenTrust.asObserved

    // The controls on the screen, read ahead while the model thinks.
    private var controls: (screen: Observation, picture: LivePicture?, at: Double)?
    private var reading: Task<Observation, Error>?
    private var readingRound = 0

    static let slowestResult = 1.5
    /// On a screen that was moving before the touch, such as a video, no rest will come.
    static let restlessResult = 0.5
    /// How many pictures in a row differed from the one before, without a touch to explain it.
    private var moving = 0
    /// Reading them takes an older iPhone a second or two, so a screen that still looks the same is not read again.
    static let controlsLifetime = 15.0
    private let idleLimit: Double
    private var askedAt = LiveSession.now()
    private var sidewaysSince: Double?

    public init(phone: any LivePhone, line: any LiveLine, width: Int, height: Int, memory: LongMemory = LongMemory(),
                confirmationSeconds: Int = 3, idleLimit: Double = 900, isInFront: @escaping @Sendable () async -> Bool = { false }) {
        self.phone = phone
        self.line = line
        self.memory = memory
        self.confirmationSeconds = confirmationSeconds
        self.idleLimit = idleLimit
        self.isInFront = isInFront
        darkroom = LiveDarkroom(width: width, height: height)
        cursor = LiveCursor(width: width, height: height)
        (statuses, statusOutput) = AsyncStream.makeStream()
        (timings, timingOutput) = AsyncStream.makeStream()
    }

    static func now() -> Double { ProcessInfo.processInfo.systemUptime }

    // MARK: - What the app calls

    /// Serves the connection until it ends, and says why it did.
    public func run() async -> LiveEnd {
        let (batches, queue) = AsyncStream<Batch>.makeStream()
        let pictures = Task { await self.sendPictures() }
        let worker = Task { for await batch in batches { await self.carryOut(batch) } }
        let reader = Task {
            for await message in self.line.messages {
                guard self.end == nil else { break }
                if let batch = self.receive(message) { queue.yield(batch) }
            }
            self.finish(.lost("The live connection closed."))
        }
        emit(.init(phase: .listening, label: "Listening"))
        while end == nil, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(20))
            if Self.now() - askedAt > idleLimit { finish(.idle) }
        }
        finish(.stopped)
        queue.finish()
        for task in [pictures, worker, reader] { task.cancel() }
        reading?.cancel()
        // A touch in flight is waited out, so nothing moves after the end.
        await worker.value
        statusOutput.finish()
        timingOutput.finish()
        return end ?? .stopped
    }

    public func stop() { finish(.stopped) }

    /// Stops the pictures and refuses every touch, for a phone call or a locked microphone.
    public func pause(_ paused: Bool) {
        isPaused = paused
        guard paused else { return }
        cursor.letGo()
        forgetScreen()
        cancelPendingConfirmation()
    }

    /// The Cancel button, or the user speaking during a countdown.
    public func cancelPendingConfirmation() {
        if countdown != nil { countdown = false }
    }

    private func finish(_ why: LiveEnd) {
        if end == nil { end = why }
        cancelPendingConfirmation()
    }

    /// Shows a status, and with `lasting` goes back to listening after that many seconds if nothing else came.
    private func emit(_ status: AgentStatus, lasting: Double? = nil) {
        statusOutput.yield(status)
        statusRound += 1
        guard let lasting else { return }
        let round = statusRound
        Task {
            try? await Task.sleep(for: .seconds(lasting))
            if round == self.statusRound, self.end == nil { self.emit(.init(phase: .listening, label: "Listening")) }
        }
    }

    // MARK: - Pictures

    private func sendPictures() async {
        var failures = 0
        while end == nil, !Task.isCancelled {
            guard !isPaused, !isTouching else {
                try? await Task.sleep(for: .milliseconds(20))
                continue
            }
            let asked = Self.now()
            do {
                let jpeg = try await phone.picture()
                failures = 0
                if let picture = await darkroom.develop(jpeg, asked: asked) {
                    sidewaysSince = nil
                    consider(picture)
                } else if let since = sidewaysSince {
                    // Said once; the call has room for an upright screen only.
                    if since > 0, Self.now() - since > 1.5 {
                        sidewaysSince = 0
                        emit(.init(phase: .done, label: "Done", detail: "I can’t see a sideways screen. Hold the iPhone upright."), lasting: 3)
                    }
                } else {
                    sidewaysSince = Self.now()
                }
            } catch {
                guard !Task.isCancelled else { return }
                failures += 1
                if failures >= 6 { return finish(.lost("The runner stopped answering. Open the runner app, then try again.")) }
                try? await Task.sleep(for: .milliseconds(400))
            }
            // A still screen is asked for less often: each picture costs the phone work.
            try? await Task.sleep(for: .milliseconds(pending != nil ? 20 : still >= 4 ? 300 : 90))
        }
    }

    private func consider(_ picture: LivePicture) {
        let before = latest
        // Taken before a touch that has begun since.
        guard !isPaused, !isTouching else { return }
        latest = picture
        let now = Self.now()
        if let pending {
            guard picture.asked >= pending.since + pending.atLeast else { return }
            // Two pictures alike since the touch: what it started has come to rest.
            let rests = before.map { $0.asked >= pending.since && picture.difference(from: $0) <= 0.01 } ?? false
            guard rests || now - pending.since >= (moving >= 3 ? Self.restlessResult : Self.slowestResult) else { return }
            show(picture, at: now)
            self.pending = nil
            resultShownAt = now
        } else {
            moving = before.map { picture.difference(from: $0) > 0.01 } == true ? moving + 1 : 0
            let changed = shown.map { picture.difference(from: $0) } ?? 1
            // The far end drops the very first ones while it sets up, so they are repeated.
            if changed < 0.0002, now - origin > 2 {
                still += 1
                guard now - shownAt >= 1 else { return }
            } else {
                still = 0
            }
            show(picture, at: now)
        }
        if let before, picture.difference(from: before) <= 0.01 { readAhead(picture) }
    }

    private func show(_ picture: LivePicture, at now: Double) {
        line.show(picture)
        shown = picture
        shownAt = now
    }

    // MARK: - Controls

    private func stillHolds(_ known: (screen: Observation, picture: LivePicture?, at: Double)) -> Bool {
        guard Self.now() - known.at < Self.controlsLifetime else { return false }
        guard let then = known.picture, let latest else { return true }
        return latest.difference(from: then) <= 0.002
    }

    private func readAhead(_ picture: LivePicture) {
        guard reading == nil, controls.map(stillHolds) != true else { return }
        read(picture)
    }

    private func read(_ picture: LivePicture?) {
        let phone = phone
        readingRound += 1
        let round = readingRound, at = Self.now()
        let task = Task { try await phone.observe(includeImage: false) }
        reading = task
        Task {
            let screen = try? await task.value
            // A touch meanwhile made it old.
            guard round == self.readingRound else { return }
            self.reading = nil
            if let screen { self.controls = (screen, picture, at) }
        }
    }

    /// What is on the screen now, from the read made ahead when that still holds.
    private func currentControls() async throws -> Observation {
        if let controls, stillHolds(controls) { return controls.screen }
        if let reading, let screen = try? await reading.value { return screen }
        let screen = try await phone.observe(includeImage: false)
        controls = (screen, latest, Self.now())
        return screen
    }

    private func forgetScreen() {
        controls = nil
        reading = nil
        readingRound += 1
    }

    // MARK: - Messages

    private struct Command: @unchecked Sendable {
        let id: String
        let body: [String: Any]
        var isNote: Bool { ["computer.ink", "computer.annotations.clear"].contains(body["type"] as? String) }
    }

    private struct Batch: Sendable {
        let commands: [Command]
        let arrived: Double
    }

    /// Deals with what needs no phone at once, and returns commands that wait their turn.
    private func receive(_ message: Data) -> Batch? {
        let arrived = Self.now()
        guard let event = try? JSONSerialization.jsonObject(with: message) as? [String: Any] else { return nil }
        switch event["type"] as? String {
        case "computer.label.updated":
            let title = (event["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty, countdown == nil { emit(.init(phase: .thinking, label: "Working", detail: String(title.prefix(120))), lasting: 6) }
        case "computer.safety.started":
            isChecking = true
        case "computer.safety.finished":
            isChecking = false
            if event["outcome"] as? String == "blocked" { finish(.blocked) }
        case "error":
            let detail = event["error"] as? [String: Any]
            let code = (detail?["code"] ?? event["code"] ?? detail?["type"]) as? String ?? "unknown error"
            finish(.lost("ChatGPT reported: \(code.prefix(60))."))
        case "session.closed":
            finish(.lost("ChatGPT ended the session."))
        case "computer.commands":
            askedAt = arrived
            let commands = (event["updates"] as? [[String: Any]] ?? []).compactMap { update -> Command? in
                guard update["op"] as? String == "ready", let id = update["command_id"] as? String, !id.isEmpty,
                      let body = update["command"] as? [String: Any] else { return nil }
                return Command(id: id, body: body)
            }
            guard !commands.isEmpty else { return nil }
            guard commands.allSatisfy(\.isNote) else { return Batch(commands: commands, arrived: arrived) }
            // An answer never waits behind a tap.
            answer(commands.map { command in (command.id, note(command)) })
        default: break
        }
        return nil
    }

    private func note(_ command: Command) -> Bool {
        if let known = receipts[command.id] { return known["status"] as? String == "succeeded" }
        var reader = LiveCursor(width: 1, height: 1)
        switch try? reader.decode(command.body, now: 0) {
        case .reply(let text), .help(let text): emit(.init(phase: .done, label: "Done", detail: text), lasting: 1.5)
        case .silent, .nothing: break
        default: return false
        }
        return true
    }

    private func answer(_ outcomes: [(id: String, worked: Bool)]) {
        let results = outcomes.map { outcome -> [String: Any] in
            if let known = receipts[outcome.id] { return known }
            var receipt: [String: Any] = ["command_id": outcome.id, "status": outcome.worked ? "succeeded" : "failed",
                                          "timestamp": Int((Self.now() - origin) * 1_000_000)]
            if !outcome.worked { receipt["code"] = "execution_failed" }
            receipts[outcome.id] = receipt
            return receipt
        }
        let message: [String: Any] = ["type": "computer.command.results", "event_id": UUID().uuidString,
                                      "results": results, "held_modifiers": [String]()]
        guard let data = try? JSONSerialization.data(withJSONObject: message), line.send(data) else {
            return finish(.lost("The live connection closed."))
        }
    }

    // MARK: - Touches

    private func carryOut(_ batch: Batch) async {
        var outcomes: [(id: String, worked: Bool)] = []
        for command in batch.commands {
            guard end == nil, !Task.isCancelled else { return }
            if receipts[command.id] != nil || outcomes.contains(where: { $0.id == command.id }) {
                outcomes.append((command.id, true))
                continue
            }
            if command.isNote {
                outcomes.append((command.id, note(command)))
                continue
            }
            do {
                let step = try cursor.decode(command.body, now: Self.now())
                try await perform(step, arrived: batch.arrived)
                outcomes.append((command.id, true))
            } catch {
                guard !Task.isCancelled else { return }
                cursor.letGo()
                outcomes.append((command.id, false))
                if let refusal = error as? LiveRefusal { emit(.init(phase: .listening, label: "Listening", detail: "")); lastRefusal = refusal.reason } else {
                    let what = (error as? LocalizedError)?.errorDescription ?? "The phone did not take the touch."
                    emit(.init(phase: .error, label: "Phone Error", detail: String(what.prefix(120))), lasting: 2)
                }
            }
        }
        guard end == nil else { return }
        answer(outcomes)
    }

    /// Why the latest command was not carried out. For the log and tests.
    public private(set) var lastRefusal: String?

    private enum Touch {
        case action(Action)
        case trace([(x: Double, y: Double)], seconds: Double, judgedAs: Action)
    }

    private func perform(_ step: LiveStep, arrived: Double) async throws {
        let label: String, kind: String, atLeast: Double
        switch step {
        case .nothing, .silent, .reply, .help: return
        case .wait(let seconds): return try await Task.sleep(for: .seconds(seconds))
        case .hangUp: return finish(.hungUp)
        case .confirm:
            emit(.init(phase: .done, label: "Done", detail: "This step needs you: please do it yourself."), lasting: 1.5)
            throw LiveRefusal("the user has to do this")
        case .remember(let fact):
            if let refusal = memory.remember(fact) { throw LiveRefusal(refusal) }
            return emit(.init(phase: .acting, label: "Remembering", detail: fact), lasting: 1.5)
        case .tap: (label, kind, atLeast) = ("Tapping", "tap", 0.12)
        case .hold: (label, kind, atLeast) = ("Holding", "hold", 0.2)
        case .drag: (label, kind, atLeast) = ("Dragging", "drag", 0.24)
        case .scroll: (label, kind, atLeast) = ("Scrolling", "scroll", 0.12)
        case .type: (label, kind, atLeast) = ("Typing", "type", 0.12)
        case .enter: (label, kind, atLeast) = ("Entering", "enter", 0.3)
        case .home: (label, kind, atLeast) = ("Going Home", "home", 0.3)
        case .search: (label, kind, atLeast) = ("Searching", "search", 0.3)
        case .open(let app): (label, kind, atLeast) = ("Opening \(app)", "open", 0.2)
        }
        let began = Self.now()
        guard !isPaused else { throw LiveRefusal("paused") }
        let checked = began + 8
        while isChecking, end == nil, Self.now() < checked { try await Task.sleep(for: .milliseconds(20)) }
        guard !isChecking, end == nil else { throw LiveRefusal("a safety check is still running") }

        // Decided after the latest result was shown, or else only what an unseen change can't spoil.
        if arrived >= resultShownAt { trust = .asObserved }
        let leaves: Bool = switch step {
        case .open, .home: true
        default: false
        }
        if await isInFront(), !leaves, step != .search { throw LiveRefusal("OmniDive itself is on the screen") }

        let touch: Touch
        var screen = Observation(jpeg: nil, width: 0, height: 0, elements: [])
        switch step {
        case .open(let app): touch = .action(.open(app: app))
        case .home: touch = .action(.home)
        case .type(let text): touch = .action(.type(text: text))
        case .enter:
            guard trust != .unknown else { throw LiveRefusal("decided from an older picture") }
            screen = try await currentControls()
            touch = .action(.enter)
        default:
            guard trust == .asObserved else { throw LiveRefusal("decided from an older picture") }
            screen = try await currentControls()
            switch step {
            case .tap(let spot, _):
                let point = LiveAim.corrected(x: spot.x * screen.width, y: spot.y * screen.height, on: screen)
                touch = .action(.tapPoint(x: point.x, y: point.y))
            case .hold(let spot, let seconds):
                let path = LiveAim.path([spot], rest: seconds, on: screen)
                touch = .trace(path.points, seconds: seconds, judgedAs: .tapPoint(x: path.points[0].x, y: path.points[0].y))
            case .drag(let spots, let rest):
                let path = LiveAim.path(spots, rest: rest, on: screen)
                let last = path.points[path.points.count - 1]
                touch = .trace(path.points, seconds: path.seconds, judgedAs: .drag(x: path.points[0].x, y: path.points[0].y, toX: last.x, toY: last.y))
            case .scroll(let share):
                let path = LiveAim.path([Spot(0.5, 0.5 + share / 2), Spot(0.5, 0.5 - share / 2)], rest: 0, on: screen)
                touch = .trace(path.points, seconds: path.seconds, judgedAs: .swipe(share > 0 ? .up : .down))
            default:
                let path = LiveAim.path([Spot(0.5, 0.3), Spot(0.5, 0.75)], rest: 0, on: screen)
                touch = .trace(path.points, seconds: path.seconds, judgedAs: .swipe(.down))
            }
        }
        let judged: Action = switch touch {
        case .action(let action), .trace(_, _, let action): action
        }
        if !leaves, !trust.permits(judged) { throw LiveRefusal("decided from an older picture") }
        // Without names, nothing could tell a risky button from another.
        if screen.unreadable, kind != "scroll", kind != "search" { throw LiveRefusal("the controls could not be read") }
        if let risk = RiskGate.risk(of: judged, in: screen) { try await countDown(to: risk) }
        try Task.checkCancellation()
        guard end == nil, !isPaused else { throw LiveRefusal("paused") }

        emit(.init(phase: .acting, label: label))
        let thought = resultShownAt > 0 && (0..<20).contains(arrived - resultShownAt) ? arrived - resultShownAt : nil
        let touchedAt = Self.now()
        isTouching = true
        do {
            defer { isTouching = false }
            switch touch {
            case .action(let action):
                if case .tap(_, let times) = step, times > 1 {
                    try await phone.perform(taps: Array(repeating: action, count: times), decidedFrom: screen)
                } else {
                    try await phone.perform(action, decidedFrom: screen)
                }
            case .trace(let points, let seconds, _):
                try await phone.trace(points, seconds: seconds)
            }
        } catch {
            forgetScreen()
            trust = .unknown
            throw error
        }
        let done = Self.now()
        trust = trust.after(judged, decidedFrom: screen)
        // A key of a keypad moves nothing: the next one needs no new picture.
        guard trust != .asObserved else {
            emit(.init(phase: .listening, label: "Listening"))
            return report(kind, thought: thought, queued: began - arrived, touched: done - touchedAt, shown: nil)
        }
        forgetScreen()
        pending = (done, atLeast)
        let deadline = done + 2.6
        while pending != nil, end == nil, !isPaused, Self.now() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let seen = pending == nil ? Self.now() - done : nil
        if pending != nil {
            pending = nil
            resultShownAt = Self.now()
        }
        emit(.init(phase: .listening, label: "Listening"))
        report(kind, thought: thought, queued: began - arrived, touched: done - touchedAt, shown: seen)
    }

    private func report(_ kind: String, thought: Double?, queued: Double, touched: Double, shown: Double?) {
        timingOutput.yield(LiveTiming(kind: kind, thought: thought, queued: max(0, queued), touched: touched, shown: shown))
    }

    private func countDown(to what: String) async throws {
        countdown = true
        defer { countdown = nil }
        for left in stride(from: confirmationSeconds, to: 0, by: -1) {
            emit(.init(phase: .confirming, label: "Confirming", detail: what, countdown: Double(left)))
            let next = Self.now() + 1
            while Self.now() < next {
                try await Task.sleep(for: .milliseconds(20))
                guard countdown == true, end == nil else {
                    emit(.init(phase: .done, label: "Cancelled", detail: what), lasting: 1.5)
                    throw LiveRefusal("the user cancelled it")
                }
            }
        }
    }
}
