// Modified by the OmniDive project (2026) from DanielOu1208/stardive.
import Foundation
import StardiveProtocol

/// The deterministic check, outside the model, for actions that send, post, pay, buy or delete.
/// The loop runs a cancellable countdown before any action this gate flags, whether or not the
/// model asked for one with `confirm`.
///
/// Taps are judged by every listed element under the point touched (the centre of the element
/// for `tap`), because a tap on the price text inside a "Pay" button presses the button. An
/// element's label and identifier are split into words, so "sendButton" and "Place Order" match
/// and "Posts" or "Payments" do not. Three kinds of element are never flagged, and a tap aimed
/// at one is never risky: keys (the keyboard's and Calculator's "Delete" erase a character),
/// text fields (tapping "Reply" or "Message" only focuses it) and switches. A label longer than
/// `longestControlName` words is content, such as a mail preview that happens to say "confirm",
/// and only its identifier is checked.
///
/// `enter` has no target element, and whether Return sends depends on the app. It is flagged
/// when the observed screen looks like a place where Return commits something: a control named
/// for sending or paying is visible (including a keyboard Return key that reads "Send"), or a
/// text field is named like a message box ("Message", "iMessage", "Reply", "Add a comment").
/// A text field's label is read whatever its length, because a phone client may append the
/// field's contents to its name ("Message (the draft so far)").
/// A search field on a screen with none of those is not flagged, so ordinary searches run
/// without a countdown. Where Return only adds a line (iMessage) the countdown is a false alarm
/// that costs three seconds; that is the side this gate errs on.
///
/// Arabic names are read too. They are compared without hamzas, vowel marks and a leading "the",
/// so the lists hold that plain form: "ارسال" for "إرسال".
public enum RiskGate {
    /// What is about to happen, when `action` needs a countdown; nil when it does not.
    public static func risk(of action: Action, in observation: Observation) -> String? {
        switch action {
        case .tap, .tapPoint, .hold:
            guard let target = observation.target(of: action), !isNeverRisky(target),
                  let point = observation.point(of: action),
                  let risky = observation.elements(atX: point.x, y: point.y).first(where: { element in
                      !isNeverRisky(element)
                          && names(of: element).contains { mentions($0, committing) || mentions($0, deleting) }
                  })
            else { return nil }
            return "Tap \(risky.label.isEmpty ? risky.identifier : risky.label)"
        case .drag(let x, let y, let toX, let toY):
            // "Slide to pay" is a drag.
            let risky = (observation.elements(atX: x, y: y) + observation.elements(atX: toX, y: toY)).first { element in
                !isNeverRisky(element) && names(of: element).contains { mentions($0, committing) || mentions($0, deleting) }
            }
            return risky.map { "Drag on \($0.label.isEmpty ? $0.identifier : $0.label)" }
        case .enter:
            return commitsOnReturn(observation) ? "Send with the Return key" : nil
        case .open:
            guard let link = action.link, let scheme = link.scheme?.lowercased() else { return nil }
            // A link can act at once: place a call, run a shortcut, pay. These only show something.
            let runs = scheme == "shortcuts" && link.absoluteString.lowercased().contains("run-shortcut")
            return harmless.contains(scheme) && !runs ? nil : "Open \(link.absoluteString.removingPercentEncoding ?? link.absoluteString)"
        default:
            return nil
        }
    }

    private static let harmless: Set<String> = [
        "http", "https", "maps", "mailto", "sms", "calshow", "music", "podcasts", "photos-redirect", "shortcuts", "shareddocuments",
        "youtube", "spotify", "whatsapp", "instagram", "twitter", "waze", "comgooglemaps", "itms-apps", "x-web-search",
    ]

    static let longestControlName = 6

    /// Words and phrases that name sending, posting, paying or buying.
    private static let committing: [[String]] = [
        ["send"], ["resend"], ["post"], ["repost"], ["reply"], ["tweet"], ["retweet"], ["publish"], ["submit"],
        ["pay"], ["buy"], ["purchase"], ["subscribe"], ["donate"], ["checkout"], ["transfer"], ["confirm"],
        ["place", "order"], ["order", "now"], ["complete", "order"],
        ["ارسال"], ["ارسل"], ["نشر"], ["انشر"], ["رد"], ["دفع"], ["ادفع"], ["شراء"], ["اشتر"], ["اشتري"], ["تاكيد"],
        ["اشتراك"], ["اشترك"], ["تبرع"], ["تحويل"], ["تقديم"], ["اطلب"], ["اتمام", "طلب"],
    ]

    /// Words that name destroying something.
    private static let deleting: [[String]] = [["delete"], ["remove"], ["erase"], ["trash"],
                                              ["حذف"], ["احذف"], ["ازالة"], ["مسح"], ["امسح"]]

    /// Words in a text field's name that mark it as a message or comment box.
    private static let messaging: [[String]] = [
        ["message"], ["imessage"], ["reply"], ["comment"], ["chat"], ["send"], ["post"], ["tweet"],
        ["رسالة"], ["رد"], ["تعليق"], ["دردشة"], ["ارسال"],
    ]

    private static func isNeverRisky(_ element: ScreenElement) -> Bool {
        element.isKey || element.isTextInput || element.isToggle
    }

    private static func commitsOnReturn(_ observation: Observation) -> Bool {
        observation.elements.contains { element in
            let vocabulary = element.isTextInput ? messaging : committing
            return !element.isToggle && names(of: element).contains { mentions($0, vocabulary) }
        }
    }

    /// The word lists that name an element: its label, unless that is long enough to be
    /// content and the element is not a text field, and its identifier.
    private static func names(of element: ScreenElement) -> [[String]] {
        let label = words(in: element.label)
        let labelIsAName = label.count <= longestControlName || element.isTextInput
        return [labelIsAName ? label : [], words(in: element.identifier)]
    }

    /// Whether `words` contains one of `phrases` as consecutive whole words.
    private static func mentions(_ words: [String], _ phrases: [[String]]) -> Bool {
        phrases.contains { phrase in
            guard words.count >= phrase.count else { return false }
            return (0...(words.count - phrase.count)).contains { Array(words[$0..<($0 + phrase.count)]) == phrase }
        }
    }

    /// Lower-case words of a label or identifier, split at punctuation, spaces and camel-case
    /// humps: "sendButton" gives ["send", "button"].
    static func words(in text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previousWasLowercase = false
        for character in text {
            let isWordCharacter = character.isLetter || character.isNumber
            if !current.isEmpty, !isWordCharacter || (character.isUppercase && previousWasLowercase) {
                words.append(current)
                current = ""
            }
            if isWordCharacter { current += character.lowercased() }
            previousWasLowercase = character.isLowercase
        }
        if !current.isEmpty { words.append(current) }
        return words.map(plainArabic)
    }

    private static func plainArabic(_ word: String) -> String {
        let plain = word.withoutArabicMarks
        return plain.hasPrefix("ال") && plain.count > 4 ? String(plain.dropFirst(2)) : plain
    }
}
