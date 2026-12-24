// Modified by the OmniDive project (2026) from DanielOu1208/stardive.
import Foundation

// The contract between Stardive's parts. Each part lives in its own package under Core/ and
// depends only on this one:
//
//   RunnerClient   implements PhoneControl against the on-phone iCTRL runner
//   ActionModels   implements ActionModel against hosted models
//   SonioxSpeech   implements SpeechRecognizing against Soniox
//   AgentLoop      drives a PhoneControl with an ActionModel and reports AgentStatus

// MARK: - What the agent sees

/// A control the user can see, taken from the runner's element list.
public struct ScreenElement: Sendable, Equatable, Codable {
    /// 1-based position in the list shown to the model. `Action.tap(element:)` refers to it.
    public var index: Int
    /// The accessibility type, such as "Button", "Key", "TextField" or "Cell".
    public var kind: String
    public var label: String
    /// The accessibility identifier; empty when the element has none.
    public var identifier: String
    /// Frame in points, origin at the top left of the screen.
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public var centerX: Double { x + width / 2 }
    public var centerY: Double { y + height / 2 }

    public init(index: Int, kind: String, label: String, identifier: String = "", x: Double, y: Double, width: Double, height: Double) {
        self.index = index
        self.kind = kind
        self.label = label
        self.identifier = identifier
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// One look at the screen.
public struct Observation: Sendable, Equatable {
    /// A JPEG of the whole screen at one pixel per point, or nil when no image was requested.
    public var jpeg: Data?
    /// A photo from the phone's camera, taken with this look while the user has the camera on.
    public var camera: Data?
    /// Screen size in points. Tap coordinates use this space.
    public var width: Double
    public var height: Double
    /// Visible elements, numbered from 1 in list order.
    public var elements: [ScreenElement]
    /// The phone could not list its elements this time: `elements` is empty, whatever the image shows.
    public var unreadable = false
    /// Bundle identifier of the app in front; empty when unknown.
    public var appBundleID: String
    public var keyboardVisible: Bool
    public var capturedAt: Date

    public init(jpeg: Data?, width: Double, height: Double, elements: [ScreenElement], appBundleID: String = "", keyboardVisible: Bool = false, capturedAt: Date = Date()) {
        self.jpeg = jpeg
        self.width = width
        self.height = height
        self.elements = elements
        self.appBundleID = appBundleID
        self.keyboardVisible = keyboardVisible
        self.capturedAt = capturedAt
    }

    public func element(_ index: Int) -> ScreenElement? {
        elements.first { $0.index == index }
    }
}

// MARK: - What the agent does

public enum SwipeDirection: String, Sendable, Codable, CaseIterable {
    case up, down, left, right
}

/// One step decided by a model.
///
/// Models write actions as text, one per line. The line format, which `ActionModels` parses and
/// documents in its prompt, is:
///
///     tap <number>              a listed element
///     hold <number>             a long press on a listed element
///     tap_xy <x> <y>            a point, in points, when no listed element fits
///     type "<text>"             into the focused field
///     enter                     the keyboard's Return, Search or Send key
///     swipe <up|down|left|right>
///     home
///     open "<app name or link>"
///     wait <seconds>
///     confirm "<what>"          the next action is risky; the loop counts down first
///     say "<text>"              a short answer for the user
///     remember "<fact>"         keep a lasting fact about the user
///     forget "<fact>"           drop one
///     learn "<task>: <steps>"   keep how something is done, as the user taught it
///     drag <x> <y> <x> <y>      press at the first point, move to the second, let go
///     watch "<what>"            an ongoing instruction: wait for the screen to change, then ask again
///     done "<few words>"        the instruction is complete
public enum Action: Sendable, Equatable {
    case tap(element: Int)
    case hold(element: Int)
    case tapPoint(x: Double, y: Double)
    case type(text: String)
    case enter
    case swipe(SwipeDirection)
    case home
    case open(app: String)
    case wait(seconds: Double)
    case confirm(what: String)
    case say(text: String)
    case remember(fact: String)
    case forget(fact: String)
    case learn(lesson: String)
    case drag(x: Double, y: Double, toX: Double, toY: Double)
    case watch(what: String)
    case done(summary: String)

    /// Whether a `PhoneControl` performs this action. The loop handles the others.
    public var touchesPhone: Bool {
        switch self {
        case .confirm, .say, .remember, .forget, .learn, .watch, .done: false
        default: true
        }
    }

    /// The link an `open` goes to, when it names one instead of an app.
    public var link: URL? {
        guard case .open(let text) = self else { return nil }
        let isLink = text.contains("://") || ["tel:", "mailto:", "sms:", "facetime:"].contains { text.lowercased().hasPrefix($0) }
        return isLink ? URL(string: text) : nil
    }

    /// Whether this is a tap on an element or at a point.
    public var isTap: Bool {
        switch self {
        case .tap, .tapPoint: true
        default: false
        }
    }
}

/// The phone would not open an app, most often because it isn't installed. The task can go on another way.
public struct AppNotOpened: LocalizedError, Equatable {
    public var app: String
    public init(app: String) { self.app = app }
    public var errorDescription: String? { "\(app) isn\u{2019}t on this iPhone, or can\u{2019}t be opened." }
}

/// The phone's eyes and hands.
public protocol PhoneControl: Sendable {
    /// Reads the screen. The image costs about as much time as the element list, so callers
    /// that only need elements pass `includeImage: false`.
    func observe(includeImage: Bool) async throws -> Observation

    /// Performs one action for which `touchesPhone` is true and returns once it has been sent,
    /// without waiting for the screen to settle. Element numbers in `action` refer to
    /// `observation`, the look the action was decided from. `open` is the exception to not
    /// waiting: it returns once the app is in front and has drawn its first screen.
    func perform(_ action: Action, decidedFrom observation: Observation) async throws

    /// Performs several taps (`tap` and `tapPoint` actions only), all decided from
    /// `observation`, in order, and returns once they have been sent. A phone that can send
    /// them in one go does: that costs little more than one tap. Either all are sent or, when
    /// this throws, it is unknown how many were.
    func perform(taps: [Action], decidedFrom observation: Observation) async throws

    /// Only the picture of the screen, a JPEG at one pixel per point. Far quicker than reading the
    /// elements, so it is how the loop tells whether a look still holds. Nil: this phone has no such way.
    func glimpse() async throws -> Data?
}

public extension PhoneControl {
    func glimpse() async throws -> Data? { nil }

    /// One at a time, for a phone with no faster way.
    func perform(taps: [Action], decidedFrom observation: Observation) async throws {
        for tap in taps { try await perform(tap, decidedFrom: observation) }
    }
}

// MARK: - The model

/// An action already performed for the current instruction, and how it went.
public struct CompletedStep: Sendable, Equatable {
    public var action: Action
    /// For a tap, the label of what it touched on the screen it was decided from. Element
    /// numbers change from one screen to the next, so the number alone would not tell a later
    /// request what was tapped. Empty for other actions and for a tap on nothing listed.
    public var target: String
    /// "ok", or a short description of what went wrong.
    public var outcome: String

    public init(action: Action, target: String = "", outcome: String = "ok") {
        self.action = action
        self.target = target
        self.outcome = outcome
    }
}

/// An earlier instruction and how it ended, so that "and tomorrow?" can be understood.
public struct Exchange: Sendable, Equatable {
    public var said: String
    public var answered: String
    /// What was done for it, oldest first, so that "what did you do?" can be answered.
    public var steps: [CompletedStep]

    public init(said: String, answered: String, steps: [CompletedStep] = []) {
        self.steps = steps
        self.said = said
        self.answered = answered
    }
}

public struct ModelRequest: Sendable {
    /// What the user asked for, with any later corrections appended on new lines.
    public var instruction: String
    public var observation: Observation
    /// Steps already performed for this instruction, oldest first.
    public var history: [CompletedStep]
    /// True while the user is still speaking: `instruction` then ends with their words so far,
    /// cut off mid-sentence, and the model is asked again as they say more.
    public var sentenceUnfinished: Bool
    /// Instructions finished a little earlier, oldest first.
    public var earlier: [Exchange]
    /// Lasting facts about the user, from earlier sessions too.
    public var known: [String]
    /// How the user taught it to do things, each "task: steps".
    public var taught: [String]
    /// What the user just did on the phone for it to learn from.
    public var shown: String?

    public init(instruction: String, observation: Observation, history: [CompletedStep] = [], sentenceUnfinished: Bool = false, earlier: [Exchange] = [], known: [String] = [], taught: [String] = [], shown: String? = nil) {
        self.instruction = instruction
        self.observation = observation
        self.history = history
        self.sentenceUnfinished = sentenceUnfinished
        self.earlier = earlier
        self.known = known
        self.taught = taught
        self.shown = shown
    }
}

public struct ModelTiming: Sendable, Equatable {
    /// Milliseconds from sending the request to the first streamed token of any kind.
    public var firstTokenMs: Double
    /// Milliseconds to the first complete action.
    public var firstActionMs: Double
    public var totalMs: Double
    public var promptTokens: Int
    public var completionTokens: Int
    /// The parts of `promptTokens` read from and written to the endpoint's cache, which have their own prices.
    public var cacheReads: Int
    public var cacheWrites: Int

    public init(firstTokenMs: Double, firstActionMs: Double, totalMs: Double, promptTokens: Int = 0, completionTokens: Int = 0, cacheReads: Int = 0, cacheWrites: Int = 0) {
        self.firstTokenMs = firstTokenMs
        self.firstActionMs = firstActionMs
        self.totalMs = totalMs
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.cacheReads = cacheReads
        self.cacheWrites = cacheWrites
    }
}

public enum ModelEvent: Sendable, Equatable {
    /// Emitted as soon as the action's line is complete, before the model finishes its reply.
    case action(Action)
    /// Emitted once, last.
    case finished(ModelTiming)
}

/// A model that turns one look at the screen into the next actions.
public protocol ActionModel: Sendable {
    /// A short name for logs and comparisons, such as "inkling-2-small".
    var name: String { get }

    /// Streams the actions the model can decide from `request.observation`, in order. Ending the
    /// consuming task cancels the network request.
    func actions(for request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error>
}

// MARK: - Speech

public enum SpeechEvent: Sendable, Equatable {
    /// The transcript so far of the utterance in progress.
    case partial(String)
    /// A finished utterance.
    case utterance(String)
    /// A recording ran on without a pause and was dropped; recognition goes on.
    case tooLong
    /// One utterance could not be recognised; the text says why. Recognition goes on.
    case missed(String)
    /// Recognition stopped working; the text says why.
    case failed(String)
}

/// Streaming speech recognition fed with microphone audio.
public protocol SpeechRecognizing: AnyObject, Sendable {
    /// Delivers events until `stop()`. Read by one consumer.
    var events: AsyncStream<SpeechEvent> { get }
    /// Opens the recognizer for mono 16-bit little-endian PCM at `sampleRate` hertz.
    func start(sampleRate: Double) async throws
    /// Adds audio. Safe to call from the audio thread; never blocks.
    func append(pcm16 audio: Data)
    func stop() async
}

// MARK: - What the user is shown

public enum AgentPhase: String, Sendable, Codable {
    case listening, thinking, acting, confirming, done, error
}

/// What the Dynamic Island should show.
public struct AgentStatus: Sendable, Equatable {
    public var phase: AgentPhase
    /// One or two words, such as "Listening", "Tapping" or "Typing".
    public var label: String
    /// A longer line for the expanded island: what was heard, an answer, or what is about to happen.
    public var detail: String
    /// Seconds left before a risky action runs, while `phase` is `.confirming`.
    public var countdown: Double?

    public init(phase: AgentPhase, label: String, detail: String = "", countdown: Double? = nil) {
        self.phase = phase
        self.label = label
        self.detail = detail
        self.countdown = countdown
    }
}
