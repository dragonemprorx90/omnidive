import Foundation
import StardiveProtocol

/// Turns utterances into actions on the phone.
///
/// A loop is one long-lived session. Every utterance is an instruction or a correction; there
/// is no filter for speech meant for someone else.
///
/// **Turns.** A turn looks at the screen (with an image), asks the model for actions and
/// performs them as they stream in, each against the look the model saw. If the reply ends
/// without `done`, or the rest of a batch can no longer be trusted (see `ScreenTrust`), the
/// loop waits for the screen to settle, looks again and asks again with the steps completed so
/// far. A turn ends at `done`, a step limit, an error or an interruption. A turn that starts
/// within a moment of an action nobody waited out (the turn it interrupted was mid-batch, or a
/// local command just ran) also waits for the screen to settle before its first look.
///
/// **Starting while the user is still speaking.** With `AgentLoopConfig.startsWhileSpeaking`, a
/// turn starts from the partial transcript as soon as it has two words, and the model is told
/// the sentence is unfinished. Steps that cannot depend on the rest of the sentence run at
/// once: opening an app, tapping a control. Everything else is held until the sentence ends:
/// typing, `enter`, `say`, `done`, non-keypad coordinates, taps in X, anything risky,
/// and any step aimed at the name the transcript
/// ends in, since "open Google" may become "open Google Translate". If the sentence then ends
/// with the words the model was asked with, the held steps run; if the user said more, or the
/// recogniser revised what it heard, the model is asked again with the newer words and the
/// steps already performed. So when the user stops speaking, the app they named is usually
/// open already and the answer for the whole sentence is often already streaming. A `wait` in
/// such a reply is the model saying nothing is certain yet and is never carried out. Until
/// something is done on the phone, the model is asked again from the look it already has, for
/// up to `AgentLoopConfig.earlyLookLifetime`, rather than from a new one each time.
///
/// **Taps sent together.** The lines of a reply arrive within milliseconds of each other, and
/// the phone takes far longer over a tap. So when a tap is about to be performed, the taps that
/// follow it in the reply and have already arrived (or arrive within
/// `AgentLoopConfig.tapGatherPause` while the screen is still trusted) go to the phone in the
/// same request, up to `AgentLoopConfig.maxTapsTogether`. Only taps that would have been
/// performed one by one anyway are joined: each permitted by `ScreenTrust` after the ones before
/// it, aimed at something on the list, not risky, and not held for the end of the sentence. A
/// whole calculation costs about one tap's time. They cannot be interrupted part-way.
///
/// **Interruptions and corrections.** New speech always interrupts: the model request in
/// flight is cancelled and no queued action runs. Whether the utterance then corrects the
/// current task or starts a fresh one follows one rule:
///
/// - While a task is running, or within `AgentLoopConfig.correctionWindow` seconds of it ending
///   (done, error or step limit), the utterance is a correction. The next turn's instruction is
///   the earlier instruction with the utterance appended on a new line, and the steps already
///   performed stay in the history, so "open Maps" then "no wait, Safari" works even when Maps
///   finished opening first, and "try again" after an error means something.
/// - Otherwise the utterance starts a fresh task with an empty history. That includes any
///   utterance after the user dismissed the task with a stop command, `stop()`, the Cancel
///   button, or a "go home" or "scroll" command: a dismissed task is never corrected.
///
/// **Local commands** ("stop", "cancel", "never mind", "go home", "home", "scroll down",
/// "scroll up"; see `LocalCommand`) never reach the model. Each halts the current task and any
/// countdown first; the navigation ones then act on the phone.
///
/// **Risky actions.** Before an action the model announced with `confirm`, or that `RiskGate`
/// flags, the loop counts down `confirmationSeconds` with a `.confirming` status once per
/// second. The Cancel button, a stop command, a new utterance, or the first partial transcript
/// of new speech cancels the countdown, and the action is never performed.
///
/// **Ongoing tasks.** A reply that ends in `watch` keeps the task going: a game, or anything to
/// keep an eye on. The loop then looks at the phone every `AgentLoopConfig.watchInterval`
/// without asking the model, and asks it again when `ScreenWatch` sees a change, or after a
/// while without one. The step limits count anew each time; `ongoingTime` and `ongoingBudget` bound
/// the whole. Speech meanwhile corrects the task as usual, and the task goes on.
///
/// **Being shown.** "Let me show you how to…" starts a `Demonstration`: the loop only looks, every
/// `AgentLoopConfig.showingInterval`, and takes what the user says as remarks. When they say they are
/// done, the model writes down what it saw with `learn`; that turn can't touch the phone.
///
/// **Status.** `statuses` starts with "Listening" and never repeats a status twice in a row.
/// While acting, `detail` is the utterance being worked on. A `say` shows its text, and if a
/// task said something, "Done" keeps that answer as its detail in place of the model's summary,
/// so an answer is not replaced the instant it appears.
public actor AgentLoop {
    /// What the Dynamic Island should show. Read by one consumer.
    public nonisolated let statuses: AsyncStream<AgentStatus>
    /// One value per task, when it ends. Read by one consumer.
    public nonisolated let metrics: AsyncStream<TaskMetrics>

    private let phone: any PhoneControl
    private let model: any ActionModel
    private let config: AgentLoopConfig
    private let clock: any AgentClock
    private let statusOutput: AsyncStream<AgentStatus>.Continuation
    private let metricsOutput: AsyncStream<TaskMetrics>.Continuation

    private var lastStatus = AgentStatus.listening
    private var assignment: Assignment?
    private var assignmentCount = 0
    /// Tells this loop's assignments from those of earlier sessions in the memory.
    private let session = UUID().uuidString
    /// The turn, local command or pause in progress. Each waits for the one it replaced to
    /// unwind before it starts, so two never use the phone at once.
    private var work: Task<Void, Never>?
    /// Pieces of work started and not yet finished, the cancelled ones still unwinding included.
    private var unfinishedWork = 0
    private var isCountingDown = false
    /// What the user is showing right now.
    private var demonstration: Demonstration?
    /// The turn that has the phone, or is queued for it, and the assignment it works on.
    private var activeTurn: (serial: Int, assignmentID: Int)?
    private var turnCount = 0
    /// Resumed when the user says more or finishes the sentence; see `nextSpeech()`.
    private var speechWaiter: CheckedContinuation<Void, Never>?
    /// Counts partials and utterances, so a waiter can tell that one arrived before it suspended.
    private var speechCount = 0
    private var glance: Glance?
    private var isGlancing = false
    /// When the loop last acted on the phone without waiting for the screen to settle
    /// afterwards; nil once it has waited.
    private var unsettledSince: Date?
    /// Whether the last thing performed was `open`, which returns only once the app is in front
    /// and its first screen is drawn (see `PhoneControl`): there is nothing left to wait out.
    private var lastTouchDrewItsScreen = false

    /// How long after an action the screen may still be moving. A turn that starts this soon
    /// after an action nobody waited out (an interrupted batch, a batch that ended in `done`, a
    /// local command) settles before it looks.
    private static let unsettledWindow: TimeInterval = 1.5
    private static let tapFreshness: TimeInterval = 2
    /// How old a look may be when a quick picture shows that the screen is still the same.
    private static let sameScreenLifetime: TimeInterval = 12
    /// The picture of the latest look, to see what an action changed.
    private var lastPicture: Data?
    private var screenSize: (width: Double, height: Double)?

    public init(
        phone: any PhoneControl,
        model: any ActionModel,
        config: AgentLoopConfig = .init(),
        clock: any AgentClock = SystemClock()
    ) {
        self.phone = phone
        self.model = model
        self.config = config
        self.clock = clock
        (statuses, statusOutput) = AsyncStream.makeStream()
        (metrics, metricsOutput) = AsyncStream.makeStream()
        statusOutput.yield(.listening)
    }

    deinit {
        statusOutput.finish()
        metricsOutput.finish()
    }

    // MARK: - What the app calls

    /// Acts on a finished utterance: a local command runs at once, anything else interrupts the
    /// running task and starts a turn. Returns immediately; the work runs in a task the loop owns.
    public func handle(utterance: String) {
        let heard = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heard.isEmpty else { return }
        if demonstration != nil {
            if Demonstration.isFinished(heard) { return learnFromDemonstration() }
            if LocalCommand(utterance: heard) != .stop {
                demonstration?.say(heard)
                emit(.beingShown("Noted: \(heard)"))
                return
            }
        } else if let name = Demonstration.announced(in: heard) {
            return beShown(name)
        }
        if let command = LocalCommand(utterance: heard) {
            run(command, heard: heard)
            return
        }

        let now = clock.now()
        if var current = assignment, !current.isSpoken, activeTurn?.assignmentID == current.id {
            // A turn is already working from this sentence's partial transcript. It carries on
            // with the finished sentence; nothing is restarted.
            current.spoken = heard
            current.isSpoken = true
            current.spokenAt = now
            assignment = current
            speechMoved()
            return
        }
        begin(heard, isSpoken: true, at: now)
    }

    /// Starts a turn on `heard`: a correction of the current task while it accepts one,
    /// otherwise a fresh task. `isSpoken` is false when `heard` is the transcript so far of a
    /// sentence the user is still speaking.
    private func begin(_ heard: String, isSpoken: Bool, at now: Date, shown: String? = nil) {
        if var corrected = assignment, corrected.acceptsCorrection(at: now, window: config.correctionWindow) {
            // A sentence whose turn died before it ended is replaced, not kept as an instruction line.
            if corrected.isSpoken { corrected.earlier = corrected.instruction }
            if corrected.ongoing != nil {
                // Half an hour of side remarks would bury what the task is.
                let lines = corrected.earlier.split(separator: "\n")
                if lines.count > 9 { corrected.earlier = (lines.prefix(1) + lines.suffix(8)).joined(separator: "\n") }
            }
            corrected.spoken = heard
            corrected.isSpoken = isSpoken
            corrected.spokenAt = isSpoken ? now : nil
            corrected.endedAt = nil
            assignment = corrected
        } else {
            assignmentCount += 1
            assignment = Assignment(id: assignmentCount, spoken: heard, isSpoken: isSpoken, spokenAt: isSpoken ? now : nil, shown: shown)
        }
        guard let assignment else { return }

        turnCount += 1
        activeTurn = (turnCount, assignment.id)
        let turn = Turn(
            serial: turnCount,
            assignmentID: assignment.id,
            heard: heard,
            startedAt: now,
            spokenAt: assignment.spokenAt,
            metrics: TaskMetrics(instruction: assignment.instruction, utteranceReceivedAt: now)
        )
        emit(.thinking(about: heard))
        startWork { await self.run(turn) }
    }

    /// Call with each partial transcript while the user is speaking.
    ///
    /// With `startsWhileSpeaking`, a partial of two or more words that is not a local command
    /// starts a turn (see "Starting while the user is still speaking" above), and later
    /// partials of the same sentence feed that turn. Otherwise, when the loop is idle it looks
    /// at the screen (it never acts), at most once per `glanceFreshness`, and the turn started
    /// next reuses the look if it is still that fresh, saving one observation. During a countdown, the first partial cancels the
    /// risky action, because the finished utterance would arrive too late to stop it; the task
    /// stays open to correction by that utterance.
    public func handle(partial: String) {
        let heard = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !heard.isEmpty, demonstration == nil else { return }
        if isCountingDown {
            isCountingDown = false
            work?.cancel()
            speechMoved()
            assignment?.endedAt = clock.now()
            emit(.listening)
            return
        }
        let now = clock.now()
        if config.startsWhileSpeaking, var current = assignment, !current.isSpoken, activeTurn?.assignmentID == current.id {
            guard current.spoken != heard else { return }
            current.spoken = heard
            assignment = current
            speechMoved()
            return
        }
        guard LocalCommand(utterance: heard) == nil else { return }
        // Nothing on the screen matters yet, and a look would keep the phone busy when the name comes.
        if config.startsWhileSpeaking, config.opensNamedApps, assignment == nil || assignment?.endedAt != nil, KnownApps.isNaming(heard),
           KnownApps.opening(heard, isFinished: false) == nil { return }
        if config.startsWhileSpeaking, Transcript.words(heard).count >= 2, !Demonstration.mayTeach(heard) {
            begin(heard, isSpoken: false, at: now)
            return
        }
        let hasFreshGlance = glance.map { now.timeIntervalSince($0.startedAt) < config.glanceFreshness } ?? false
        guard unfinishedWork == 0, !isGlancing, !hasFreshGlance else { return }
        isGlancing = true
        glance = Glance(startedAt: now, look: Task { try await self.takeGlance() })
    }

    /// Cancels the countdown before a risky action, which is then never performed, and ends the
    /// task. Does nothing when no countdown is running.
    public func cancelPendingConfirmation() {
        guard isCountingDown else { return }
        dismiss(showing: .halted("Cancelled", detail: lastStatus.detail))
    }

    /// Halts the current task and any countdown. The loop stays ready for the next utterance.
    public func stop() {
        dismiss(showing: .halted("Stopped", detail: ""))
    }

    // MARK: - Work

    /// Cancels the work in progress and queues `body` to run once that work has unwound.
    private func startWork(_ body: @escaping @Sendable () async -> Void) {
        let previous = work
        previous?.cancel()
        speechMoved()
        isCountingDown = false
        unfinishedWork += 1
        work = Task {
            await previous?.value
            await body()
            self.unfinishedWork -= 1
        }
    }

    /// Ends the task for good (it will not be corrected), shows `status`, then returns to listening.
    private func dismiss(showing status: AgentStatus) {
        if let assignment, assignment.endedAt == nil, !assignment.history.isEmpty { remember("Not finished: the user stopped it", for: assignment.id) }
        assignment = nil
        demonstration = nil
        emit(status)
        startWork { await self.returnToListening() }
    }

    private func returnToListening() async {
        try? await clock.sleep(seconds: config.outcomePause)
        guard !Task.isCancelled else { return }
        emit(.listening)
    }

    private func emit(_ status: AgentStatus) {
        guard status != lastStatus else { return }
        lastStatus = status
        statusOutput.yield(status)
    }

    // MARK: - Being shown

    /// Watches the user do something, touching nothing.
    private func beShown(_ name: String) {
        assignment = nil
        guard config.memory.isLearning else {
            emit(.failed(.limit("Turn on \u{201C}Learn about me\u{201D} in Settings first.")))
            return startWork { await self.returnToListening() }
        }
        demonstration = Demonstration(name: name, startedAt: clock.now())
        emit(.beingShown("Show me. Say \u{201C}done\u{201D} at the end."))
        startWork { await self.watchDemonstration() }
    }

    private func watchDemonstration() async {
        _ = await collectGlance()
        var failures = 0
        while !Task.isCancelled, let shown = demonstration {
            guard shown.screens < Demonstration.maxScreens, clock.now().timeIntervalSince(shown.startedAt) < Demonstration.longest else {
                return learnFromDemonstration()
            }
            do {
                let look = try await onPhone { try await self.phone.observe(includeImage: false) }
                demonstration?.see(look)
                failures = 0
            } catch {
                guard !Task.isCancelled, let failure = error as? TaskFailure else { return }
                failures += 1
                if failures >= 5 {
                    demonstration = nil
                    emit(.failed(failure))
                    return await returnToListening()
                }
            }
            try? await clock.sleep(seconds: config.showingInterval)
        }
    }

    /// Ends the showing and has the model write down what it saw.
    private func learnFromDemonstration() {
        guard let shown = demonstration else { return }
        demonstration = nil
        guard shown.showsSomething else {
            emit(.failed(.limit("I saw nothing change on the screen. Say \u{201C}watch me\u{201D} and try again.")))
            return startWork { await self.returnToListening() }
        }
        assignment = nil
        begin(shown.name.isEmpty ? "Learn what I just showed you" : "Learn how to \(shown.name), as I just showed you", isSpoken: true, at: clock.now(), shown: shown.record)
    }

    // MARK: - Local commands

    private func run(_ command: LocalCommand, heard: String) {
        switch command {
        case .stop:
            dismiss(showing: .halted("Stopped", detail: heard))
        case .home:
            runOnPhone(.home, heard: heard)
        case .scrollDown:
            // Content further down comes into view when the finger moves up.
            runOnPhone(.swipe(.up), heard: heard)
        case .scrollUp:
            runOnPhone(.swipe(.down), heard: heard)
        case .controlCenter:
            pullDown(fromRight: true, heard: heard)
        case .notifications:
            pullDown(fromRight: false, heard: heard)
        }
    }

    /// Halts the current task, then performs one action the user asked for directly.
    private func runOnPhone(_ action: Action, heard: String) {
        assignment = nil
        emit(.acting(action, detail: heard))
        startWork {
            await self.performLocal(action)
        }
    }

    /// Opens Control Center or the notifications, with the finger from the top edge.
    private func pullDown(fromRight: Bool, heard: String) {
        assignment = nil
        emit(.acting(.open(app: fromRight ? "Control Center" : "Notifications"), detail: heard))
        startWork { await self.pullDownNow(fromRight: fromRight) }
    }

    private func pullDownNow(fromRight: Bool) async {
        do {
            _ = await collectGlance()
            if screenSize == nil {
                let look = try await onPhone { try await self.phone.observe(includeImage: false) }
                screenSize = (look.width, look.height)
            }
            guard let size = screenSize else { return }
            let x = size.width * (fromRight ? 0.93 : 0.5)
            // Measured on an iPhone XR: a longer pull flips Control Center to its next page, and a
            // shorter one lets the notifications spring back.
            await performLocal(.drag(x: x, y: 2, toX: x, toY: size.height * (fromRight ? 0.25 : 0.7)))
        } catch {
            guard !Task.isCancelled, let failure = error as? TaskFailure else { return }
            emit(.failed(failure))
            await returnToListening()
        }
    }

    private func performLocal(_ action: Action) async {
        do {
            // A look still in flight is waited out, so the phone is never asked two things at
            // once, and dropped: it shows the screen before this action.
            _ = await collectGlance()
            try Task.checkCancellation()
            // Home and vertical paging use neither coordinates nor elements.
            let observation = Observation(jpeg: nil, width: 0, height: 0, elements: [])
            // Cancellation of the request doesn't undo a gesture that reached the phone.
            defer { unsettledSince = clock.now() }
            try await onPhone { try await self.phone.perform(action, decidedFrom: observation) }
            emit(.listening)
        } catch {
            guard !Task.isCancelled, let failure = error as? TaskFailure else { return }
            emit(.failed(failure))
            await returnToListening()
        }
    }

    // MARK: - Turns

    /// Runs one turn to its end, reports its outcome and metrics, then returns to listening.
    private func run(_ start: Turn) async {
        var turn = start
        do {
            try Task.checkCancellation()
            try await pursue(&turn)
            turn.metrics.outcome = .done
        } catch {
            if turn.isDone {
                turn.metrics.outcome = .done
            } else if Task.isCancelled {
                turn.metrics.outcome = .interrupted
            } else {
                let failure = error as? TaskFailure ?? .model(TaskFailure.describe(error))
                end(turn.assignmentID)
                emit(.failed(failure))
                turn.metrics.outcome = .failed(failure.detail)
            }
        }
        if !Task.isCancelled { noteSentenceEnd(in: &turn) }
        if activeTurn?.serial == turn.serial {
            if turn.startedAt != turn.spokenAt, let assignment { turn.metrics.instruction = assignment.instruction }
            activeTurn = nil
        }
        // Times are counted from the end of the sentence, or from the start of a turn whose
        // sentence never ended, so work done while the user was speaking shows as negative.
        let reference = turn.spokenAt ?? turn.startedAt
        turn.metrics.utteranceReceivedAt = reference
        turn.metrics.startedEarlyBy = max(0, reference.timeIntervalSince(turn.startedAt))
        turn.metrics.firstActionEmittedAfter = turn.firstEmittedAt?.timeIntervalSince(reference)
        turn.metrics.firstActionPerformedAfter = turn.firstPerformedAt?.timeIntervalSince(reference)
        turn.metrics.totalTime = clock.now().timeIntervalSince(reference)
        metricsOutput.yield(turn.metrics)
        guard !Task.isCancelled else { return }
        await returnToListening()
    }

    /// Looks, asks and acts until the model says `done`. Throws `TaskFailure` for a failure and
    /// `CancellationError` when the turn was interrupted.
    private func pursue(_ turn: inout Turn) async throws {
        if try await openNamedApp(&turn) { return }
        var observation = try await firstLook()
        var lookedAt = clock.now()
        while true {
            emit(.thinking(about: heard(in: turn)))
            lastPicture = observation.jpeg
            if observation.width > 0 { screenSize = (observation.width, observation.height) }
            let before = observation
            let performed = turn.metrics.actions
            let end = try await runBatch(decidedFrom: observation, turn: &turn)
            if case .done = end { return }
            if case .watch(let what, let touched) = end {
                observation = try await watch(for: what, afterTouching: touched, from: observation, turn: &turn)
                lookedAt = clock.now()
                continue
            }
            // Checked before settling and looking, which would only delay the error. Calls
            // made while the user was speaking are bounded by the speech itself.
            guard turn.metrics.modelCalls - turn.metrics.earlyModelCalls - turn.callsBefore < config.maxModelCalls else {
                throw TaskFailure.limit("Stopped after \(config.maxModelCalls) model calls without finishing")
            }
            switch end {
            case .done, .watch:
                return
            case .reconsider(let checked):
                observation = checked
            case .askAgain where clock.now().timeIntervalSince(lookedAt) <= config.earlyLookLifetime:
                continue
            case .askAgain, .lookAgain(afterTouching: false):
                if !observation.unreadable, observation.camera == nil, try await stillTheSame(observation) {
                    observation.capturedAt = clock.now()
                } else {
                    observation = try await onPhone { try await self.phone.observe(includeImage: true) }
                }
            case .lookAgain(afterTouching: true) where lastTouchDrewItsScreen:
                observation = try await onPhone { try await self.phone.observe(includeImage: true) }
                unsettledSince = nil
            case .lookAgain(afterTouching: true):
                observation = try await settledLook()
            }
            if turn.metrics.actions > performed {
                noteTapResult(before: before, after: observation, turn: &turn)
            } else if !before.sameControls(as: observation) {
                turn.missedPoint = nil
            }
            lookedAt = clock.now()
        }
    }

    /// Opens an app the sentence starts by naming, without a look or the model, often before the sentence
    /// is over. True when that was all of it. Otherwise the model goes on from the opened app.
    private func openNamedApp(_ turn: inout Turn) async throws -> Bool {
        guard config.opensNamedApps, let assignment, try owns(turn), assignment.earlier.isEmpty, assignment.history.isEmpty, assignment.shown == nil,
              let app = KnownApps.opening(assignment.spoken, isFinished: assignment.isSpoken) else { return false }
        let action = Action.open(app: app.name)
        // A look still in flight is waited out: the phone does one thing at a time.
        _ = await collectGlance()
        try Task.checkCancellation()
        emit(.acting(action, detail: heard(in: turn)))
        do {
            try await perform([action], decidedFrom: Observation(jpeg: nil, width: 0, height: 0, elements: []), turn: &turn)
        } catch is AppNotOpened {
            return false
        }
        while let now = self.assignment, try owns(turn) {
            guard let rest = KnownApps.opening(now.spoken, isFinished: now.isSpoken), rest.name == app.name, rest.isAll else { return false }
            if now.isSpoken { break }
            try await nextSpeech()
        }
        noteSentenceEnd(in: &turn)
        record(CompletedStep(action: .done(summary: "")), for: turn.assignmentID)
        end(turn.assignmentID)
        turn.isDone = true
        let name = app.name.split(separator: " ").map(\.capitalized).joined(separator: " ")
        remember("Opened \(name)", for: turn.assignmentID)
        emit(.done("Opened \(name)."))
        return true
    }

    /// Waits until the screen changes, without asking the model, and returns the look to ask it with.
    private func watch(for what: String, afterTouching touched: Bool, from decided: Observation, turn: inout Turn) async throws -> Observation {
        guard try owns(turn) else { throw CancellationError() }
        if assignment?.ongoing == nil { assignment?.ongoing = (clock.now(), config.spent()) }
        emit(.watching(what))
        turn.actionsBefore = turn.metrics.actions
        turn.callsBefore = turn.metrics.modelCalls - turn.metrics.earlyModelCalls
        // What changed while the model was thinking counts too, unless the task's own steps changed it.
        var look = touched ? try await settledLook() : decided
        turn.screen.begin(at: look)
        turn.idleWatches = touched ? 0 : turn.idleWatches + 1
        // Each time it woke for nothing, it is asked less soon.
        let earliest = clock.now().addingTimeInterval(touched ? 0 : min(15, pow(2, Double(min(turn.idleWatches, 5) - 1)) - 1))
        let latest = clock.now().addingTimeInterval(touched ? config.firstRecheck : config.recheck)
        var failures = 0
        while true {
            try checkOngoing(turn)
            try await clock.sleep(seconds: config.watchInterval)
            do {
                look = try await onPhone { try await self.phone.observe(includeImage: true) }
                failures = 0
            } catch let failure as TaskFailure {
                failures += 1
                if failures >= 5 { throw failure }
                continue
            }
            let changed = turn.screen.changed(look)
            if (changed && clock.now() >= earliest) || clock.now() >= latest {
                noteWatch(changed ? "the screen changed" : "nothing seemed to change", for: turn.assignmentID)
                return look
            }
        }
    }

    /// Ends an ongoing task that has used up its time or money.
    private func checkOngoing(_ turn: Turn) throws {
        guard let ongoing = assignment?.ongoing else { return }
        let limit: String
        if clock.now().timeIntervalSince(ongoing.since) >= config.ongoingTime {
            limit = "\(Int(config.ongoingTime / 60)) minutes"
        } else if config.spent() - ongoing.spentBefore >= config.ongoingBudget {
            limit = String(format: "$%.2f of Claude credit", config.ongoingBudget)
        } else {
            return
        }
        remember("Not finished: paused at the limit of \(limit)", for: turn.assignmentID)
        throw TaskFailure.limit("Paused after \(limit). Say \u{201C}keep going\u{201D} to carry on.")
    }

    /// Only the last of several watches in a row is worth telling the model.
    private func noteWatch(_ outcome: String, for assignmentID: Int) {
        guard assignment?.id == assignmentID else { return }
        if case .watch? = assignment?.history.last?.action { assignment?.history.removeLast() }
        record(CompletedStep(action: .watch(what: ""), outcome: outcome), for: assignmentID)
    }

    /// Waits, with the configured strategy, for the screen to stop changing.
    private func settle() async throws {
        try await onPhone {
            try await self.config.settling.waitUntilSettled(phone: self.phone, clock: self.clock)
        }
        unsettledSince = nil
    }

    /// Waits for the screen to stop changing and returns a look at it.
    private func settledLook() async throws -> Observation {
        let before = lastPicture
        let look = try await onPhone {
            try await self.config.settling.settledLook(phone: self.phone, clock: self.clock, before: before)
        }
        unsettledSince = nil
        return look
    }

    private enum BatchEnd {
        case done
        case reconsider(Observation)
        /// The model must decide again from a new look. `afterTouching` is false when the batch
        /// performed nothing on the phone, so there is no change to wait out.
        case lookAgain(afterTouching: Bool)
        /// The task goes on once the screen changes.
        case watch(String, afterTouching: Bool)
        /// Nothing was performed; the same look can serve a revised instruction or target.
        case askAgain
    }

    /// Keep this on the ordinary action path so cancellation, countdowns, target freshness
    /// and action limits apply even when no model is needed.
    private func openPostComposer(on initial: Observation, turn: inout Turn) async throws -> BatchEnd {
        var screen = initial
        if !PostComposer.isX(screen) {
            let launch = ReplyEvents()
            launch.add(.action(.open(app: "X")))
            launch.end(.success(()))
            _ = try await carryOut(launch, decidedFrom: screen, askedWhileHearing: nil, turn: &turn)
            screen = try await onPhone { try await self.phone.observe(includeImage: false) }
        }
        if !PostComposer.editorVisible(screen), PostComposer.button(on: screen) == nil {
            try await clock.sleep(seconds: 0.15)
            try Task.checkCancellation()
            screen = try await onPhone { try await self.phone.observe(includeImage: false) }
        }
        let steps = ReplyEvents()
        if !PostComposer.editorVisible(screen) {
            guard let target = PostComposer.button(on: screen) else {
                throw TaskFailure.phone("Couldn't identify the Compose post button. Open X's Home tab and try again.")
            }
            steps.add(.action(.tap(element: target.index)))
        }
        steps.add(.action(.done(summary: "Post editor open")))
        steps.end(.success(()))
        let result = try await carryOut(steps, decidedFrom: screen, askedWhileHearing: nil, openingPost: true, turn: &turn)
        guard case .done = result else {
            throw TaskFailure.phone("Couldn't verify the post editor. Stopped without another tap.")
        }
        return .done
    }

    private func remember(_ answer: String, for id: Int) {
        guard let assignment, assignment.id == id else { return }
        config.memory.finished(Exchange(said: assignment.instruction, answered: answer, steps: assignment.history.filter(\.action.touchesPhone).suffix(12)), id: "\(session) \(id)", at: clock.now())
    }

    private func earlierExchanges(before id: Int) -> [Exchange] {
        config.memory.earlier(than: "\(session) \(id)", at: clock.now())
    }

    /// Makes one model call and performs the actions of its reply as they arrive.
    private func runBatch(decidedFrom observation: Observation, turn: inout Turn) async throws -> BatchEnd {
        try Task.checkCancellation()
        if try !sentenceHasEnded(for: turn), turn.metrics.earlyModelCalls >= config.maxEarlyModelCalls {
            // Enough asked on half a sentence; the next request waits for the whole of it.
            while try !sentenceHasEnded(for: turn) { try await nextSpeech() }
        }
        guard let assignment, try owns(turn) else { throw CancellationError() }
        noteSentenceEnd(in: &turn)
        let early = !assignment.isSpoken
        if PostComposer.requested(assignment.spoken, on: observation) {
            if early {
                _ = try await speechAfter(assignment.spoken, for: turn)
                return .askAgain
            }
            return try await openPostComposer(on: observation, turn: &turn)
        }
        let request = ModelRequest(
            instruction: assignment.instruction, observation: observation,
            // The steps of a long game would cost more than they tell.
            history: assignment.ongoing == nil ? assignment.history : assignment.history.suffix(24),
            sentenceUnfinished: early, earlier: earlierExchanges(before: assignment.id), known: config.memory.told,
            taught: config.memory.taught, shown: assignment.shown
        )
        turn.metrics.modelCalls += 1
        if early { turn.metrics.earlyModelCalls += 1 }
        let call = ModelCall(model: model, request: request)
        // The request stops when the loop stops reading the reply early, and at the moment the
        // turn is interrupted, even if an action is in flight on the phone just then.
        defer { call.cancel() }
        return try await withTaskCancellationHandler {
            try await carryOut(call.events, decidedFrom: observation, askedWhileHearing: early ? assignment.spoken : nil, turn: &turn)
        } onCancel: {
            call.cancel()
        }
    }

    /// Performs a reply's actions in order, each against `observation`, until the reply ends,
    /// the model says `done`, or an action arrives that the screen can no longer be trusted for.
    ///
    /// `askedWhileHearing` is the transcript the model was asked with if the user was still
    /// speaking then. Such a reply was written without the end of the sentence, so until the
    /// sentence ends with those very words its actions are treated as described under "Starting
    /// while the user is still speaking".
    private func carryOut(
        _ reply: ReplyEvents,
        decidedFrom observation: Observation,
        askedWhileHearing: String?,
        openingPost: Bool = false,
        turn: inout Turn
    ) async throws -> BatchEnd {
        var trust = ScreenTrust.asObserved
        var announcedRisk: String?
        var sawAction = false
        var touchedPhone = false
        var expectsEditor = false
        // Nil once the sentence has ended as the model heard it; the reply is then an ordinary one.
        var heardThen = askedWhileHearing
        do {
            while let event = try await reply.next() {
                try Task.checkCancellation()
                guard case .action(let action) = event else {
                    if case .finished(let timing) = event { turn.metrics.modelTimings.append(timing) }
                    continue
                }
                // After `done` the reply is read to its end only to collect its timing.
                if turn.isDone { continue }
                if turn.firstEmittedAt == nil { turn.firstEmittedAt = clock.now() }
                sawAction = true

                if let asked = heardThen {
                    if PostComposer.requested(heard(in: turn), on: observation) {
                        return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
                    }
                    var speech = try speech(since: asked, for: turn)
                    // "wait" is the model saying that nothing is certain yet. It is never carried
                    // out: the model is asked again when the user has said more or has finished.
                    if case .wait = action { continue }
                    let needsRest = needsRestOfSentence(action, on: observation, heard: asked)
                    if needsRest, speech == .unchanged { speech = try await speechAfter(asked, for: turn) }
                    switch speech {
                    case .endedAsAsked:
                        heardThen = nil
                        noteSentenceEnd(in: &turn)
                    case .saidMore where !needsRest, .unchanged:
                        break
                    case .saidMore, .revised:
                        return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
                    }
                }

                switch action {
                case .done where onlyLearning(turn) && !hasLearned(turn) && turn.answer == nil:
                    record(CompletedStep(action: action, outcome: "not done: nothing was learned yet; use learn"), for: turn.assignmentID)
                    return .lookAgain(afterTouching: false)
                case .done(let summary):
                    if expectsEditor {
                        let checked = try await settledLook()
                        let opened = openingPost ? PostComposer.editorVisible(checked) : checked.openedEditor(since: observation)
                        guard opened else { return .reconsider(checked) }
                    }
                    record(CompletedStep(action: action), for: turn.assignmentID)
                    end(turn.assignmentID)
                    turn.isDone = true
                    remember(turn.answer ?? summary, for: turn.assignmentID)
                    emit(.done(turn.answer ?? summary))
                case .say(let text):
                    record(CompletedStep(action: action), for: turn.assignmentID)
                    turn.answer = text
                    emit(.acting(action, detail: text))
                case .remember(let fact):
                    let refusal = config.memory.remember(fact)
                    record(CompletedStep(action: action, outcome: refusal ?? "ok"), for: turn.assignmentID)
                    if refusal == nil { emit(.acting(action, detail: fact)) }
                case .forget(let fact):
                    let refusal = config.memory.forget(fact)
                    record(CompletedStep(action: action, outcome: refusal ?? "ok"), for: turn.assignmentID)
                    if refusal == nil { emit(.acting(action, detail: fact)) }
                case .learn(let lesson):
                    let refusal = config.memory.learn(lesson)
                    record(CompletedStep(action: action, outcome: refusal.map { "failed: \($0)" } ?? "ok"), for: turn.assignmentID)
                    // The rest of the reply takes for granted that it was learned.
                    if refusal != nil { return .lookAgain(afterTouching: touchedPhone) }
                    emit(.acting(action, detail: lesson))
                case .confirm(let what):
                    announcedRisk = what
                case .watch(let what):
                    return .watch(what, afterTouching: touchedPhone)
                default:
                    if onlyLearning(turn) {
                        record(CompletedStep(action: action, outcome: "not done: only learn what was shown"), for: turn.assignmentID)
                        return .lookAgain(afterTouching: false)
                    }
                    guard trust.permits(action) else { return .lookAgain(afterTouching: touchedPhone) }
                    guard turn.metrics.actions - turn.actionsBefore < config.maxActions else {
                        throw TaskFailure.limit("Stopped after \(config.maxActions) actions without finishing")
                    }
                    if let problem = observation.problem(with: action) {
                        record(CompletedStep(action: action, outcome: "failed: \(problem)"), for: turn.assignmentID)
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    if observation.repeatsEditorTap(action, missed: turn.unconfirmedEditor) {
                        throw TaskFailure.phone("The editor didn't open. Stopped before tapping the same button again.")
                    }
                    if turn.missedPoint?.repeats(action) == true {
                        throw TaskFailure.phone("The last taps didn't change the controls. Stopped before tapping there again.")
                    }
                    if action.isTap, let conflict = observation.conflictingTap(action, instruction: heard(in: turn)) {
                        record(CompletedStep(action: action, outcome: conflict), for: turn.assignmentID)
                        return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
                    }
                    if config.confirmationSeconds > 0, let risk = announcedRisk ?? RiskGate.risk(of: action, in: observation) {
                        try await countDown(to: risk)
                    }
                    announcedRisk = nil
                    // Taps that follow in the same reply go to the phone with this one, as
                    // long as each would have been performed anyway: see `tapsTogether`.
                    var together = [action]
                    var trustAfter = trust.after(action, decidedFrom: observation)
                    while action.isTap, together.count < config.maxTapsTogether {
                        if trustAfter == .asObserved, config.tapGatherPause > 0 {
                            await reply.waitForArrival(upTo: config.tapGatherPause)
                            try Task.checkCancellation()
                            if let asked = heardThen, try speech(since: asked, for: turn) == .revised {
                                return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
                            }
                        }
                        let performed = turn.metrics.actions - turn.actionsBefore + together.count
                        guard let next = reply.takeArrivedAction(where: { tap in
                            guard tap.isTap, trustAfter.permits(tap), performed < config.maxActions,
                                  observation.problem(with: tap) == nil,
                                  turn.missedPoint?.repeats(tap) != true,
                                  !observation.repeatsEditorTap(tap, missed: turn.unconfirmedEditor),
                                  observation.conflictingTap(tap, instruction: heard(in: turn)) == nil,
                                  RiskGate.risk(of: tap, in: observation) == nil else { return false }
                            guard let asked = heardThen else { return true }
                            return !needsRestOfSentence(tap, on: observation, heard: asked)
                        }) else { break }
                        together.append(next)
                        trustAfter = trustAfter.after(next, decidedFrom: observation)
                    }
                    var aimed = action.isTap
                    switch action {
                    case .drag, .hold: aimed = true
                    default: break
                    }
                    if aimed, clock.now().timeIntervalSince(observation.capturedAt) >= Self.tapFreshness {
                        // A picture is needed only where no control is listed.
                        let unlisted = together.contains { step in
                            observation.point(of: step).map { observation.elements(atX: $0.x, y: $0.y).isEmpty } ?? false
                        }
                        var places = together.compactMap { observation.point(of: $0) }
                        if case .drag(_, _, let toX, let toY) = action { places.append((toX, toY)) }
                        var holds = try await stillTheSame(observation, around: places)
                        if !holds {
                            let fresh = try await onPhone { try await self.phone.observe(includeImage: unlisted) }
                            holds = (!openingPost || PostComposer.button(on: fresh) != nil) && together.allSatisfy({ fresh.stillShows($0, from: observation) })
                        }
                        guard holds else {
                            record(CompletedStep(action: action, outcome: "not tapped: target changed; choose from the new screen"),
                                   for: turn.assignmentID)
                            return .lookAgain(afterTouching: touchedPhone)
                        }
                        if let asked = heardThen, try speech(since: asked, for: turn) == .revised {
                            return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
                        }
                    }
                    emit(.acting(action, detail: heard(in: turn)))
                    do {
                        try await perform(together, decidedFrom: observation, turn: &turn)
                    } catch is AppNotOpened {
                        // The model sees that it failed and can take another way.
                        return .lookAgain(afterTouching: touchedPhone)
                    }
                    expectsEditor = together.last.flatMap { observation.target(of: $0)?.editorKind } != nil
                    if trustAfter != .asObserved { turn.unconfirmedEditor = nil }
                    touchedPhone = true
                    trust = trustAfter
                }
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            if turn.isDone { return .done }
            if let failure = error as? TaskFailure { throw failure }
            guard let asked = heardThen else { throw TaskFailure.model(TaskFailure.describe(error)) }
            // A request made on half a sentence may fail quietly: the model is asked again
            // once the user has said more.
            _ = try await speechAfter(asked, for: turn)
            return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
        }
        // A stream whose reader was cancelled ends quietly, so cancellation is checked here.
        try Task.checkCancellation()
        if turn.isDone { return .done }
        if let asked = heardThen {
            // Everything the words so far allow is done. If the user has said more meanwhile,
            // the model is asked again at once; otherwise waiting for more words is also the
            // time the screen needs to settle.
            if try speech(since: asked, for: turn) != .unchanged {
                return touchedPhone ? .lookAgain(afterTouching: true) : .askAgain
            }
            guard touchedPhone else {
                _ = try await speechAfter(asked, for: turn)
                return .askAgain
            }
            if lastTouchDrewItsScreen { unsettledSince = nil } else { try await settle() }
            _ = try await speechAfter(asked, for: turn)
            return .lookAgain(afterTouching: false)
        }
        guard sawAction else { throw TaskFailure.model("The model returned no actions") }
        return .lookAgain(afterTouching: touchedPhone)
    }

    // MARK: - Speech in progress

    /// What the user has said since a model request was made with the transcript `asked`.
    private enum Speech: Equatable {
        /// Still speaking, and nothing new was heard.
        case unchanged
        /// More words followed, and those of `asked` stand.
        case saidMore
        /// The recogniser changed words of `asked`.
        case revised
        /// The sentence ended with exactly the words of `asked`.
        case endedAsAsked
    }

    /// Whether `turn` is still the one working on the current assignment. Throws
    /// `CancellationError` when it is not: the task was dismissed or another turn took over.
    private func owns(_ turn: Turn) throws -> Bool {
        guard let assignment, assignment.id == turn.assignmentID, activeTurn?.serial == turn.serial else {
            throw CancellationError()
        }
        return true
    }

    private func sentenceHasEnded(for turn: Turn) throws -> Bool {
        guard let assignment, try owns(turn) else { throw CancellationError() }
        return assignment.isSpoken
    }

    private func speech(since asked: String, for turn: Turn) throws -> Speech {
        guard let assignment, try owns(turn) else { throw CancellationError() }
        if Transcript.sameWords(assignment.spoken, asked) { return assignment.isSpoken ? .endedAsAsked : .unchanged }
        return Transcript.extends(assignment.spoken, asked) ? .saidMore : .revised
    }

    /// Waits until the user has said more than `asked` or the sentence has ended.
    private func speechAfter(_ asked: String, for turn: Turn) async throws -> Speech {
        while true {
            let speech = try speech(since: asked, for: turn)
            if speech != .unchanged { return speech }
            try await nextSpeech()
        }
    }

    /// Suspends until the next partial or utterance. Throws `CancellationError` when the work
    /// is cancelled first.
    private func nextSpeech() async throws {
        try Task.checkCancellation()
        let seen = speechCount
        await withTaskCancellationHandler {
            await withCheckedContinuation { (wake: CheckedContinuation<Void, Never>) in
                if speechCount != seen || Task.isCancelled {
                    wake.resume()
                } else {
                    speechWaiter = wake
                }
            }
        } onCancel: {
            Task { await self.speechMoved() }
        }
        try Task.checkCancellation()
    }

    /// Wakes the turn waiting in `nextSpeech()`, if one is.
    private func speechMoved() {
        speechCount += 1
        speechWaiter?.resume()
        speechWaiter = nil
    }

    /// Whether an action from a reply written on the unfinished transcript `heard` must wait
    /// for the end of the sentence: it writes or reports something, it is risky, or it is aimed
    /// at the name the transcript ends in, which the next word may change.
    private func needsRestOfSentence(_ action: Action, on observation: Observation, heard: String) -> Bool {
        switch action {
        case .done, .say, .remember, .forget, .learn, .confirm, .watch, .type, .enter, .drag, .hold:
            return true
        case .wait, .swipe, .home:
            return false
        case .open(let app):
            // A link is often a search, and the rest of the question is still coming.
            return action.link != nil || Transcript.endsInside(heard, name: app)
        case .tap, .tapPoint:
            // In X, "create a new…" can still mean a post or a message.
            if PostComposer.isX(observation) { return true }
            if case .tapPoint(let x, let y) = action, !observation.isOnKeypad(x: x, y: y) { return true }
            if RiskGate.risk(of: action, in: observation) != nil { return true }
            guard let target = observation.target(of: action) else { return false }
            return Transcript.endsInside(heard, name: target.label)
        }
    }

    /// Whether the turn is there to write down what the user showed. Once they say more, it may act again.
    private func onlyLearning(_ turn: Turn) -> Bool {
        guard let assignment, assignment.id == turn.assignmentID else { return false }
        return assignment.shown != nil && assignment.earlier.isEmpty
    }

    private func hasLearned(_ turn: Turn) -> Bool {
        assignment?.history.contains { if case .learn = $0.action { $0.outcome == "ok" } else { false } } == true
    }

    /// Records when the sentence a turn started early on ended, once it has.
    private func noteSentenceEnd(in turn: inout Turn) {
        guard turn.spokenAt == nil, let assignment, assignment.id == turn.assignmentID,
              activeTurn?.serial == turn.serial, assignment.isSpoken else { return }
        turn.spokenAt = assignment.spokenAt
    }

    /// The latest transcript of the sentence a turn works on, for the status detail.
    private func heard(in turn: Turn) -> String {
        guard let assignment, assignment.id == turn.assignmentID, activeTurn?.serial == turn.serial else { return turn.heard }
        return assignment.spoken
    }

    /// Shows the seconds left, once per second, before a risky action. Throws
    /// `CancellationError` when anything cancels the countdown.
    private func countDown(to what: String) async throws {
        isCountingDown = true
        for secondsLeft in stride(from: config.confirmationSeconds, to: 0, by: -1) {
            emit(.confirming(what, secondsLeft: secondsLeft))
            try await clock.sleep(seconds: 1)
            try Task.checkCancellation()
        }
        isCountingDown = false
    }

    /// Performs actions and records how they went, even when the turn is interrupted while
    /// they are in flight: the next turn's model should know what may have happened.
    ///
    /// `actions` is one action, or several taps for the phone to send together.
    private func perform(_ actions: [Action], decidedFrom observation: Observation, turn: inout Turn) async throws {
        func target(_ action: Action) -> String { observation.target(of: action)?.label ?? "" }
        do {
            if actions.count == 1 {
                try await phone.perform(actions[0], decidedFrom: observation)
            } else {
                try await phone.perform(taps: actions, decidedFrom: observation)
            }
        } catch {
            if Task.isCancelled {
                unsettledSince = clock.now()
                for action in actions {
                    record(CompletedStep(action: action, target: target(action), outcome: "interrupted; it may not have happened"), for: turn.assignmentID)
                }
                throw CancellationError()
            }
            let failure = TaskFailure.phone(TaskFailure.describe(error))
            let triedBefore = assignment?.history.contains { $0.action == actions[0] && $0.outcome.hasPrefix("failed") } == true
            for action in actions {
                record(CompletedStep(action: action, target: target(action), outcome: "failed: \(failure.detail)"), for: turn.assignmentID)
            }
            if error is AppNotOpened, !triedBefore { throw error }
            throw failure
        }
        unsettledSince = clock.now()
        if case .open? = actions.last, actions.last?.link == nil { lastTouchDrewItsScreen = true } else { lastTouchDrewItsScreen = false }
        for action in actions { record(CompletedStep(action: action, target: target(action)), for: turn.assignmentID) }
        turn.metrics.actions += actions.count
        if turn.firstPerformedAt == nil { turn.firstPerformedAt = clock.now() }
        try Task.checkCancellation()
    }

    /// Runs a phone request for a turn or local command. Its failure becomes a
    /// `TaskFailure.phone`; if the work was cancelled meanwhile, the result is discarded and
    /// `CancellationError` thrown.
    private func onPhone<T: Sendable>(_ request: @Sendable () async throws -> T) async throws -> T {
        do {
            let result = try await request()
            try Task.checkCancellation()
            return result
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw TaskFailure.phone(TaskFailure.describe(error))
        }
    }

    private func noteTapResult(before: Observation, after: Observation, turn: inout Turn) {
        let previousPoint = turn.missedPoint
        turn.missedPoint = nil
        guard assignment?.id == turn.assignmentID, let step = assignment?.history.last,
              step.action.isTap, step.outcome == "ok", let index = assignment?.history.indices.last else { return }
        if let target = before.target(of: step.action), target.editorKind != nil {
            let opened = after.openedEditor(since: before)
            if !opened, before.appBundleID == after.appBundleID { turn.unconfirmedEditor = target }
            assignment?.history[index].outcome = opened
                ? "editor opened" : "touch sent, no editor visible; check the screen before continuing"
        } else if case .tapPoint(let x, let y) = step.action, let old = ScreenPicture(before), let new = ScreenPicture(after),
                  !new.matches(old, x: x, y: y, on: after) {
            // Something unlisted reacted, such as a piece on a board.
            return
        } else if before.sameControls(as: after), ScreenTrust.asObserved.after(step.action, decidedFrom: before) == .unknown {
            assignment?.history[index].outcome = "touch sent, controls unchanged; do not blindly repeat"
            if case .tapPoint(let x, let y) = step.action, !before.keyboardVisible {
                turn.missedPoint = MissedPoint(x: x, y: y, previous: previousPoint)
            }
        }
    }

    /// Adds a step to the history of the assignment a turn belongs to. A turn that outlived its
    /// assignment (the user dismissed it) records nothing.
    private func record(_ step: CompletedStep, for assignmentID: Int) {
        guard assignment?.id == assignmentID else { return }
        assignment?.history.append(step)
    }

    /// Marks an assignment as ended now, which starts its correction window.
    private func end(_ assignmentID: Int) {
        guard assignment?.id == assignmentID else { return }
        assignment?.endedAt = clock.now()
    }

    // MARK: - Looking

    /// The look a turn starts from: the glance taken during speech when it is fresh enough,
    /// otherwise a new observation. When the loop acted on the phone a moment ago and never
    /// waited for the result, the screen may still be moving, so no glance is trusted and the
    /// new observation is taken after settling.
    private func firstLook() async throws -> Observation {
        let glance = await collectGlance()
        try Task.checkCancellation()
        let now = clock.now()
        if let unsettledSince, now.timeIntervalSince(unsettledSince) < Self.unsettledWindow {
            return try await settledLook()
        } else if let glance, now.timeIntervalSince(glance.finishedAt) <= config.glanceFreshness {
            // Counted from when the look came back: a slow look (the Home Screen takes most of
            // a second) is no older than one made now would be.
            return glance.seen
        } else if var seen = glance?.seen, seen.camera == nil, try await stillTheSame(seen) {
            seen.capturedAt = now
            return seen
        }
        return try await onPhone { try await self.phone.observe(includeImage: true) }
    }

    /// Whether the screen still looks as in `look`, told from a quick picture. `points` are the
    /// places about to be touched, where nothing at all may have changed.
    private func stillTheSame(_ look: Observation, around points: [(x: Double, y: Double)] = []) async throws -> Bool {
        guard clock.now().timeIntervalSince(look.capturedAt) < Self.sameScreenLifetime, look.width > 0, look.height > 0,
              let then = Glimpse(look.jpeg), let picture = try await onPhone({ try await self.phone.glimpse() }), let now = Glimpse(picture) else { return false }
        return now.matches(then, around: points.map { ($0.x / look.width, $0.y / look.height) })
    }

    /// Takes the glance, if there is one, waiting for it to finish so that two requests to the
    /// phone never overlap. Nil when there was no glance or it failed.
    private func collectGlance() async -> (seen: Observation, finishedAt: Date)? {
        guard let glance else { return nil }
        self.glance = nil
        return try? await glance.look.value
    }

    private func takeGlance() async throws -> (seen: Observation, finishedAt: Date) {
        defer { isGlancing = false }
        let seen = try await phone.observe(includeImage: true)
        return (seen, clock.now())
    }
}

/// The instruction the loop is working on, kept after it ends so that a prompt follow-up can
/// correct it.
private struct Assignment {
    let id: Int
    /// The instruction lines from earlier utterances that the current one corrects; empty for
    /// a fresh task.
    var earlier = ""
    /// The utterance being worked on: its transcript so far while `isSpoken` is false.
    var spoken: String
    /// Whether the user has finished saying `spoken`.
    var isSpoken: Bool
    /// When they finished.
    var spokenAt: Date?
    /// Steps performed for this instruction across all of its turns, oldest first.
    var history: [CompletedStep] = []
    /// When the last turn ended; nil while one is running.
    var endedAt: Date?
    /// Set once the task turned out to be one that goes on: when that was, and what the model had cost until then.
    var ongoing: (since: Date, spentBefore: Double)?
    /// What the user showed for it to learn from.
    var shown: String?

    /// What the user asked for, with corrections on new lines.
    var instruction: String { earlier.isEmpty ? spoken : earlier + "\n" + spoken }

    func acceptsCorrection(at time: Date, window: TimeInterval) -> Bool {
        guard let endedAt else { return true }
        return time.timeIntervalSince(endedAt) <= window
    }
}

/// The state of one turn, owned by the task that runs it.
private struct Turn: Sendable {
    let serial: Int
    let assignmentID: Int
    /// The transcript that started the turn, shown as the status detail.
    let heard: String
    let startedAt: Date
    /// When the sentence ended; nil while a turn started early is still hearing it.
    var spokenAt: Date?
    var metrics: TaskMetrics
    var firstEmittedAt: Date?
    var firstPerformedAt: Date?
    var unconfirmedEditor: ScreenElement?
    var missedPoint: MissedPoint?
    /// What an ongoing task has learned about the screen, and how often in a row it woke for nothing.
    var screen = ScreenWatch()
    var idleWatches = 0
    /// The step counts when an ongoing task last woke; the limits count from there.
    var actionsBefore = 0
    var callsBefore = 0
    /// The text of the turn's latest `say`.
    var answer: String?
    /// Whether the model has declared the instruction complete.
    var isDone = false
}

/// A look at the screen taken while the user was still speaking.
private struct Glance {
    let startedAt: Date
    /// The look and when it came back.
    let look: Task<(seen: Observation, finishedAt: Date), Error>
}
