import Foundation

/// Puts one sentence together from a recogniser that may start over in the middle of it.
///
/// Apple Speech ends its recognition by itself now and then, and on iOS 18 its text can begin
/// again from nothing after a short pause. The words from before belong to the same sentence.
public struct SpokenSentence {
    private var kept = ""
    private var current = ""
    /// The recogniser closed the part it was writing; what comes next may be a new part.
    private var closed = false

    public init() {}

    public var text: String { [kept, current].filter { !$0.isEmpty }.joined(separator: " ") }

    /// Takes the recogniser's text so far. Returns whether the sentence changed.
    public mutating func hear(_ heard: String, closing: Bool = false) -> Bool {
        let new = heard.trimmingCharacters(in: .whitespacesAndNewlines), before = text
        // A last result is sometimes empty; the words already heard stand.
        if !new.isEmpty {
            if startsOver(new) { startOver() }
            current = new
            closed = false
        }
        if closing { closed = true }
        return text != before
    }

    /// The recogniser was started again; what it heard so far stays.
    public mutating func startOver() {
        kept = text
        current = ""
        closed = false
    }

    private func startsOver(_ new: String) -> Bool {
        let old = Self.words(current), next = Self.words(new)
        guard let first = old.first, let start = next.first else { return false }
        let halved = next.count * 2 <= old.count
        // A recogniser also corrects itself, but then it rarely drops half of the words and the first one.
        return closed ? first != start || halved : first != start && halved
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Whether the sentence is over. `unchanged` is how long no new word came, `quiet` how long no voice was heard.
    public static func isOver(_ text: String, unchanged: TimeInterval, quiet: TimeInterval) -> Bool {
        let words = words(text)
        // Nobody ends on "and"; and who talks for longer also thinks for longer.
        let pause = words.last.map(unfinished.contains) == true ? 1.8 : words.count > 8 ? 1.1 : 0.7
        // Text comes later than the voice, so silence decides; in a noisy room there is none.
        return min(unchanged, quiet) >= pause || unchanged >= 2.5
    }

    private static let unfinished: Set<String> = [
        "and", "or", "but", "so", "then", "because", "if", "when", "to", "the", "a", "an", "my", "your", "his", "her", "their", "for", "with",
        "of", "from", "um", "uh", "like", "can", "could", "please", "musa",
        // A verb still waits for its object.
        "open", "launch", "call", "send", "text", "message", "search", "find", "play", "show", "tell", "set", "turn", "go", "make", "write", "type", "tap", "و", "او", "ثم", "الى", "من", "في", "على",
    ]
}

/// Tells how long nobody has spoken, from the loudness of the microphone's buffers.
public struct VoiceMeter {
    private var recent: [(seconds: TimeInterval, level: Float)] = []
    public private(set) var quiet: TimeInterval = 0

    public init() {}

    /// `level` is the root mean square of samples between -1 and 1.
    public mutating func add(level: Float, seconds: TimeInterval) {
        recent.append((seconds, level))
        var total = recent.reduce(0) { $0 + $1.seconds }
        while total > 3, recent.count > 1 { total -= recent.removeFirst().seconds }
        // Their quiet moments are the room, also while someone talks.
        let room = recent.map(\.level).sorted()[recent.count / 10]
        // As in CommandAudio: 90 of 32768, or clearly louder than the room.
        quiet = level > max(0.0027, min(room, 0.02) * 2.2) ? 0 : quiet + seconds
    }
}
