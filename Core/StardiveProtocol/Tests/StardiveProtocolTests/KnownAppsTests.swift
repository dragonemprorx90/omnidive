import XCTest
@testable import StardiveProtocol

final class KnownAppsTests: XCTestCase {
    func testWhatASentenceOpens() {
        func opens(_ text: String, finished: Bool = true) -> String? { KnownApps.opening(text, isFinished: finished).map { $0.name + ($0.isAll ? "" : "+") } }
        XCTAssertEqual(opens("Open WhatsApp."), "whatsapp")
        XCTAssertEqual(opens("open Whats App please"), "whatsapp")
        XCTAssertEqual(opens("Can you open the Settings app"), "settings")
        XCTAssertEqual(opens("open up YouTube and search for cats"), "youtube+")
        XCTAssertEqual(opens("open Google", finished: false), nil, "may become Google Maps")
        XCTAssertEqual(opens("open Google"), "google")
        XCTAssertEqual(opens("open Google Maps", finished: false), "google maps")
        XCTAssertEqual(opens("open WhatsApp", finished: false), "whatsapp")
        for other in ["open my father's chat", "open photos of Rome", "open control center", "open", "don't open WhatsApp", "close WhatsApp", "open WhatsApp settings"] {
            XCTAssertNil(opens(other), other)
        }
    }

    func testStillNaming() {
        for text in ["open", "Open the", "open wh", "open goo", "launch"] { XCTAssertTrue(KnownApps.isNaming(text), text) }
        for text in ["open my father", "what time", "opening hours", "open WhatsApp and"] { XCTAssertFalse(KnownApps.isNaming(text), text) }
    }
}
