import Foundation
import StardiveProtocol

/// Pages about how the iPhone and its apps work. A request gets only the few that fit it: all of them
/// would cost time on every look and bury what matters.
public struct PhoneGuide: Sendable {
    public struct Page: Codable, Sendable, Equatable {
        public var id: String
        /// Words and phrases a user would say, in lower case.
        public var keywords: [String]
        /// Bundle ids of the apps the page is about.
        public var apps: [String]
        public var text: String
    }

    private struct Entry {
        var page: Page
        var phrases: [[String]]
    }

    private let entries: [Entry]
    /// How many pages share a phrase: the fewer, the more it tells.
    private let shared: [[String]: Int]

    static let mostPages = 3
    /// App names that are also what people say without meaning the app.
    private static let everyday: Set<String> = ["messages", "phone", "photos", "notes", "mail", "watch", "books", "music", "maps", "clock", "camera", "contacts", "files", "weather", "google"]
    static let mostCharacters = 4200

    public init(_ pages: [Page]) {
        entries = pages.map { page in Entry(page: page, phrases: Array(Set(page.keywords.map(Self.words))).filter { !$0.isEmpty }) }
        shared = Dictionary(entries.flatMap { $0.phrases.map { ($0, 1) } }, uniquingKeysWith: +)
    }

    /// Nil when the file is missing or broken: the assistant then works without it.
    public init?(file: URL?) {
        guard let file, let data = try? Data(contentsOf: file), let pages = try? JSONDecoder().decode([Page].self, from: data), !pages.isEmpty else { return nil }
        self.init(pages)
    }

    /// What to do when a step went wrong.
    static let recovery = "recovery"

    /// The pages for an instruction given while `app` is in front, best first; when it is `stuck`, also how to get out.
    public func pages(for instruction: String, app: String, stuck: Bool = false) -> [Page] {
        let fitting = pages(for: instruction, app: app)
        guard stuck, !fitting.contains(where: { $0.id == Self.recovery }), let help = entries.first(where: { $0.page.id == Self.recovery }) else { return fitting }
        return fitting.prefix(Self.mostPages - 1) + [help.page]
    }

    private func pages(for instruction: String, app: String) -> [Page] {
        let said = Self.words(instruction)
        let named = Set(KnownApps.bundleIDs.filter { name, _ in !Self.everyday.contains(name) && Self.contains(said, Self.words(name)) }.map(\.value))
        let scored = entries.enumerated().compactMap { index, entry -> (score: Double, index: Int, page: Page)? in
            var score = 0.0
            for phrase in entry.phrases where Self.contains(said, phrase) {
                score += Double(phrase.count) * 2 / Double(shared[phrase] ?? 1).squareRoot()
            }
            // The app alone is no reason: on the way through it the instruction decides.
            if !named.isDisjoint(with: entry.page.apps) {
                // "Call Ali on WhatsApp" has the words of "WhatsApp call" with others between them.
                score += 2 + (entry.phrases.contains { $0.count > 1 && Set($0).isSubset(of: said) } ? 1.5 : 0)
            } else if score > 0, entry.page.apps.contains(app) { score += 1.5 }
            return score >= 1 ? (score, index, entry.page) : nil
        }.sorted { ($0.score, $1.index) > ($1.score, $0.index) }
        guard let best = scored.first?.score else { return [] }
        var chosen: [Page] = [], length = 0
        for candidate in scored where candidate.score >= best * 0.45 && chosen.count < Self.mostPages {
            guard chosen.isEmpty || length + candidate.page.text.count <= Self.mostCharacters else { continue }
            chosen.append(candidate.page)
            length += candidate.page.text.count
        }
        return chosen
    }

    /// Words that say nothing about the topic: "archive this chat" is "archive chat".
    private static let small: Set<String> = ["a", "an", "the", "this", "that", "my", "your", "me", "to", "of", "please", "all", "some", "is", "are", "can", "you", "i", "it", "what", "whats", "how", "who"]

    static func words(_ text: String) -> [String] {
        text.lowercased().replacingOccurrences(of: "\u{2019}", with: "").replacingOccurrences(of: "'", with: "")
            .split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !small.contains($0) }.map { word in
                // "alarms" and "alarm" are the same thing here.
                word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
            }
    }

    private static func contains(_ words: [String], _ phrase: [String]) -> Bool {
        guard !phrase.isEmpty, words.count >= phrase.count else { return false }
        return (0...(words.count - phrase.count)).contains { Array(words[$0..<($0 + phrase.count)]) == phrase }
    }
}
