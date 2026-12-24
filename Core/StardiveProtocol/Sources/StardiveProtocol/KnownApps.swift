import Foundation

/// Apps that can be opened by name at once: no look at the screen, no model, no lookup in the App Store.
public enum KnownApps {
    public static let bundleIDs: [String: String] = [
        // Apple's
        "app store": "com.apple.AppStore", "books": "com.apple.iBooks", "calculator": "com.apple.calculator", "calendar": "com.apple.mobilecal",
        "camera": "com.apple.camera", "clock": "com.apple.mobiletimer", "compass": "com.apple.compass", "contacts": "com.apple.MobileAddressBook",
        "facetime": "com.apple.facetime", "files": "com.apple.DocumentsApp", "find my": "com.apple.findmy", "fitness": "com.apple.Fitness",
        "health": "com.apple.Health", "magnifier": "com.apple.Magnifier", "mail": "com.apple.mobilemail", "apple maps": "com.apple.Maps", "maps": "com.apple.Maps",
        "measure": "com.apple.measure", "messages": "com.apple.MobileSMS", "apple music": "com.apple.Music", "music": "com.apple.Music", "notes": "com.apple.mobilenotes",
        "passwords": "com.apple.Passwords", "phone": "com.apple.mobilephone", "photos": "com.apple.mobileslideshow", "podcasts": "com.apple.podcasts",
        "reminders": "com.apple.reminders", "safari": "com.apple.mobilesafari", "settings": "com.apple.Preferences", "shortcuts": "com.apple.shortcuts",
        "stocks": "com.apple.stocks", "translate": "com.apple.Translate", "voice memos": "com.apple.VoiceMemos", "wallet": "com.apple.Passbook",
        "watch": "com.apple.Bridge", "weather": "com.apple.weather",
        // Others
        "chatgpt": "com.openai.chat", "chrome": "com.google.chrome.ios", "claude": "com.anthropic.claude", "discord": "com.hammerandchisel.discord",
        "facebook": "com.facebook.Facebook", "gmail": "com.google.Gmail", "google": "com.google.GoogleMobile", "google maps": "com.google.Maps",
        "google photos": "com.google.photos", "instagram": "com.burbn.instagram", "messenger": "com.facebook.Messenger", "netflix": "com.netflix.Netflix",
        "outlook": "com.microsoft.Office.Outlook", "reddit": "com.reddit.Reddit", "snapchat": "com.toyopagroup.picaboo", "spotify": "com.spotify.client",
        "teams": "com.microsoft.skype.teams", "telegram": "ph.telegra.Telegraph", "tiktok": "com.zhiliaoapp.musically", "twitter": "com.atebits.Tweetie2",
        "waze": "com.waze.iphone", "whatsapp": "net.whatsapp.WhatsApp", "youtube": "com.google.ios.youtube", "youtube music": "com.google.ios.youtubemusic",
    ]

    /// What speech recognition makes of some names.
    private static let heardAs = ["whats app": "whatsapp", "what's app": "whatsapp", "you tube": "youtube", "chat gpt": "chatgpt", "face time": "facetime",
                                  "tik tok": "tiktok", "snap chat": "snapchat", "find my iphone": "find my", "g mail": "gmail"]
    private static let verbs = ["open up", "open", "launch"]
    private static let after: Set<String> = ["and", "then"]

    /// The app a sentence starts by opening, and whether that is the whole of it so far: "open WhatsApp"
    /// or "open WhatsApp and find Ali". Nil also while the name may still become another ("Google" Maps).
    public static func opening(_ sentence: String, isFinished: Bool) -> (name: String, isAll: Bool)? {
        guard let rest = afterVerb(sentence) else { return nil }
        var words = rest
        if ["the", "my"].contains(words.first) { words.removeFirst() }
        for length in stride(from: min(3, words.count), through: 1, by: -1) {
            var name = words.prefix(length).joined(separator: " ")
            name = heardAs[name] ?? name
            guard bundleIDs[name] != nil else { continue }
            var left = Array(words.dropFirst(length))
            if left.first == "app" { left.removeFirst() }
            if ["please", "now"].contains(left.first), left.count == 1 { left = [] }
            if left.isEmpty {
                let longer = (Array(bundleIDs.keys) + Array(heardAs.keys)).contains { $0.hasPrefix(name + " ") }
                return isFinished || !longer ? (name, true) : nil
            }
            // "Open Photos of Rome" is about something in it, not the app alone.
            return after.contains(left[0]) ? (name, false) : nil
        }
        return nil
    }

    /// Whether the sentence so far only says that something is to be opened, and perhaps the start of a name.
    public static func isNaming(_ sentence: String) -> Bool {
        guard var words = afterVerb(sentence) else { return false }
        if ["the", "my"].contains(words.first) { words.removeFirst() }
        let start = words.joined(separator: " ")
        return start.isEmpty || (Array(bundleIDs.keys) + Array(heardAs.keys)).contains { $0.hasPrefix(start) }
    }

    private static func afterVerb(_ sentence: String) -> [String]? {
        var words = sentence.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
            .split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
        while let first = words.first, ["please", "ok", "okay", "now", "can", "you", "um", "uh"].contains(first) { words.removeFirst() }
        for verb in verbs {
            let parts = verb.split(separator: " ").map(String.init)
            if words.starts(with: parts) { return Array(words.dropFirst(parts.count)) }
        }
        return nil
    }
}
