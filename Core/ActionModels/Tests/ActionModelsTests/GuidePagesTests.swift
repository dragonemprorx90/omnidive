import XCTest
@testable import ActionModels

/// The real pages, asked for with sentences people say.
final class GuidePagesTests: XCTestCase {
    private static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "../../../../App/ios18.json")

    func testTheRightPageIsAmongThoseChosen() throws {
        let guide = try XCTUnwrap(PhoneGuide(file: Self.file))
        var misses: [String] = []
        for (said, page) in Self.sentences {
            let ids = guide.pages(for: said, app: "").map(\.id)
            if !ids.contains(where: { $0.contains(page) }) { misses.append("\(said) -> \(ids), not \(page)") }
        }
        print("GUIDE \(Self.sentences.count - misses.count) of \(Self.sentences.count) sentences got their page")
        misses.forEach { print("GUIDE miss:", $0) }
        XCTAssertLessThanOrEqual(misses.count, Self.sentences.count / 12)
    }

    func testSmallTalkGetsNone() throws {
        let guide = try XCTUnwrap(PhoneGuide(file: Self.file))
        for said in ["How are you", "What is seven times eight", "Who was Einstein", "Thank you", "Yes"] {
            XCTAssertEqual(guide.pages(for: said, app: "").map(\.id), [], said)
        }
    }

    private static let sentences: [(String, String)] = [
        ("Open my father's chat", "relative"), ("Open my dad's chat in WhatsApp", "relative"), ("Set an alarm for six thirty", "clock-alarms"),
        ("Delete all my alarms", "clock-alarms"), ("Set a timer for ten minutes", "timers"), ("Turn on dark mode", "dark-mode"),
        ("Make the screen brighter", "brightness"), ("Connect to the wifi", "wifi"), ("Turn off Bluetooth", "bluetooth"), ("Turn on do not disturb", "do-not-disturb"),
        ("How much battery do I have", "battery"), ("Turn on low power mode", "battery"), ("Change my wallpaper", "wallpaper"), ("Turn on the hotspot", "hotspot"),
        ("Translate good morning to Arabic", "translat"), ("Remind me to buy milk at five", "reminders"), ("Add a meeting to my calendar tomorrow", "calendar"),
        ("What's the weather in Dubai", "weather"), ("Navigate to Dubai Mall", "maps"), ("Take me home with Waze", "waze"), ("Play a song on Spotify", "spotify"),
        ("Search YouTube for cats", "youtube"), ("Send a voice message on WhatsApp", "whatsapp-send"), ("Archive this chat", "archive"), ("Mute the family group", "whatsapp-mute"),
        ("Call Ali on WhatsApp", "whatsapp-calls"), ("Post a story on Instagram", "instagram"), ("Close all my Safari tabs", "safari-tabs"), ("Clear my browsing history", "history"),
        ("Install Telegram from the App Store", "app-store"), ("Update all my apps", "app-manage"), ("Make a shortcut that opens Spotify", "shortcuts"),
        ("Make an automation that runs every morning", "automation"), ("Find my AirPods", "find-my"), ("Turn off notifications for Snapchat", "notifications"),
        ("Ask ChatGPT what a black hole is", "chatgpt"), ("How much storage is left", "storage"), ("Refresh my apps in SideStore", "sidestore"),
        ("Google the price of an iPhone", "web-search"), ("Send an email to my teacher", "mail"), ("Turn my homework in on Teams", "teams"),
        ("Block this number", "block"), ("Text my mother in Messages", "message"), ("Find the picture of my passport", "photos"), ("Crop this photo", "photos-edit"),
        ("Write a note about the meeting", "notes"), ("Record my screen", "screen-recording"), ("Turn on the flashlight", "control-center"), ("Clear my notifications", "notification"),
        ("Close all the apps", "close-apps"), ("Add a widget to my home screen", "widget"), ("Move this app to another page", "home-screen"), ("Copy this text and paste it in Notes", "edit-text"),
        ("Type in Arabic", "keyboard"), ("Zip these files", "files"), ("Schedule this message for tomorrow", "message"), ("FaceTime my brother", "facetime"),
    ]
}
