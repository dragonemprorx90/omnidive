// Modified by the OmniDive project (2026) from DanielOu1208/stardive.
import Foundation

/// An utterance the loop acts on itself, at once, without asking the model.
///
/// A command is recognised only when it is the whole utterance after normalising: case and
/// punctuation are ignored, filler words ("please", "okay", "now", "just", "um", "uh") are
/// dropped and an immediately repeated word counts once, so "Stop!", "please stop" and
/// "stop stop stop" all stop. A longer instruction that merely contains a command, such as
/// "stop the timer" or "scroll down and tap Save", goes to the model.
///
/// The same commands work in Arabic, compared without hamzas and vowel marks.
///
/// "Go back" is deliberately absent: iOS has no universal back, so the model handles it.
enum LocalCommand: Equatable {
    /// Halt the current task and any countdown.
    case stop
    /// Press Home.
    case home
    /// Reveal content further down the page.
    case scrollDown
    /// Reveal content further up the page.
    case scrollUp
    case controlCenter
    case notifications

    init?(utterance: String) {
        switch Self.normalised(utterance) {
        case "stop", "stop it", "cancel", "cancel it", "cancel that", "never mind", "nevermind",
             "توقف", "قف", "وقف", "الغاء", "الغي", "الغ", "خلاص":
            self = .stop
        case "home", "go home", "الشاشة الرييسية", "الصفحة الرييسية", "الرييسية",
             "ارجع للشاشة الرييسية", "ارجع الى الشاشة الرييسية", "ارجع للرييسية", "روح للرييسية":
            self = .home
        case "scroll down", "انزل", "انزل تحت", "مرر لاسفل":
            self = .scrollDown
        case "scroll up", "اصعد", "اطلع فوق", "مرر لاعلى":
            self = .scrollUp
        case "open control center", "open the control center", "open control centre", "open the control centre", "show control center", "control center", "control centre",
             "افتح مركز التحكم", "مركز التحكم":
            self = .controlCenter
        case "open notifications", "open my notifications", "open the notifications", "show notifications", "show my notifications", "show me my notifications", "open notification center",
             "open the notification center", "notification center", "افتح الاشعارات", "الاشعارات":
            self = .notifications
        default:
            return nil
        }
    }

    private static let filler: Set<String> = ["please", "ok", "okay", "now", "just", "um", "uh", "رجاء", "الان"]

    /// Lower-case words joined by single spaces, without punctuation, filler or stutters.
    static func normalised(_ utterance: String) -> String {
        var words: [String] = []
        let spoken = utterance.lowercased()
            .withoutArabicMarks
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        for word in spoken.map(String.init) where !filler.contains(word) && word != words.last {
            words.append(word)
        }
        return words.joined(separator: " ")
    }
}

/// Turns the app's camera on or off. Like a `LocalCommand` it must be the whole utterance, but the app acts on it.
/// "Open the camera" counts only while OmniDive is in front: elsewhere it is the phone's Camera app.
public enum CameraCommand: Equatable {
    case on, off

    public init?(utterance: String, inFront: Bool = false) {
        switch LocalCommand.normalised(utterance) {
        case "open the camera", "open camera", "open your camera", "افتح الكاميرا":
            guard inFront else { return nil }
            self = .on
        case "look", "look at this", "look here", "see this", "open your eyes", "open your eye", "open eyes", "open up your eyes", "use the camera", "use your camera",
             "camera on", "turn on the camera", "turn on your camera", "turn the camera on", "turn your camera on",
             "شوف", "شوف هذا", "شوف هذي", "انظر", "انظر الى هذا", "افتح عينك", "افتح عيونك", "شغل الكاميرا":
            self = .on
        case "close your eyes", "close your eye", "close eyes", "stop looking", "camera off", "turn off the camera", "turn off your camera",
             "turn the camera off", "turn your camera off",
             "غمض عينك", "غمض عيونك", "اطفي الكاميرا", "طفي الكاميرا", "اغلق الكاميرا":
            self = .off
        default:
            return nil
        }
    }
}

extension String {
    /// Without hamzas and vowel marks, which speech and apps write or leave out as they please.
    /// Foundation's diacritic folding leaves Arabic as it is. Text without Arabic is unchanged.
    var withoutArabicMarks: String {
        guard unicodeScalars.contains(where: { (0x0600...0x06FF).contains($0.value) }) else { return self }
        return String(UnicodeScalarView(decomposedStringWithCanonicalMapping.unicodeScalars.filter {
            $0.properties.generalCategory != .nonspacingMark
        }))
    }
}
