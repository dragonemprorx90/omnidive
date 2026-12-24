import StardiveProtocol
import XCTest
@testable import ActionModels

final class PhoneGuideTests: XCTestCase {
    private let guide = PhoneGuide([
        .init(id: "alarms", keywords: ["alarm", "wake me up", "snooze"], apps: ["com.apple.mobiletimer"], text: "ALARMS"),
        .init(id: "timers", keywords: ["timer", "countdown"], apps: ["com.apple.mobiletimer"], text: "TIMERS"),
        .init(id: "whatsapp-chat", keywords: ["chat", "message", "open chat"], apps: ["net.whatsapp.WhatsApp"], text: "CHATS"),
        .init(id: "whatsapp-status", keywords: ["status"], apps: ["net.whatsapp.WhatsApp"], text: "STATUS"),
        .init(id: "messages", keywords: ["message", "imessage", "sms"], apps: ["com.apple.MobileSMS"], text: "SMS"),
        .init(id: "recovery", keywords: ["nothing happened"], apps: [], text: "RECOVER"),
    ])

    private func ids(_ instruction: String, app: String = "") -> [String] { guide.pages(for: instruction, app: app).map(\.id) }

    func testTheRightPagesAreChosen() {
        XCTAssertEqual(ids("Delete all my alarms"), ["alarms"])
        XCTAssertEqual(ids("Set a timer for ten minutes"), ["timers"])
        XCTAssertEqual(ids("Wake me up at six"), ["alarms"])
        XCTAssertEqual(ids("What is seven times eight"), [])
        XCTAssertEqual(ids("Send a message to Ali", app: "net.whatsapp.WhatsApp").first, "whatsapp-chat")
        XCTAssertEqual(ids("Post a status on WhatsApp").first, "whatsapp-status")
        XCTAssertEqual(ids("play music", app: "net.whatsapp.WhatsApp"), [], "the app in front alone is no reason")
        XCTAssertLessThanOrEqual(ids("alarm timer chat status message").count, PhoneGuide.mostPages)
    }

    func testTheyReachTheModelAndABrokenFileDoesNoHarm() throws {
        var configuration = ChatCompletionsActionModel.claude(.haiku, apiKey: "k").configuration
        configuration.guide = guide
        let screen = Observation(jpeg: nil, width: 414, height: 896, elements: [])
        let sent = try ChatCompletionsActionModel(configuration).makeURLRequest(for: .init(instruction: "Set an alarm", observation: screen))
        let text = String(decoding: try XCTUnwrap(sent.httpBody), as: UTF8.self)
        XCTAssertTrue(text.contains("ALARMS"))
        XCTAssertFalse(text.contains("TIMERS"))
        let missed = CompletedStep(action: .tap(element: 1), outcome: "touch sent, controls unchanged; do not blindly repeat")
        let retry = try ChatCompletionsActionModel(configuration).makeURLRequest(for: .init(instruction: "Set an alarm", observation: screen, history: [missed]))
        let help = String(decoding: try XCTUnwrap(retry.httpBody), as: UTF8.self)
        XCTAssertTrue(help.contains("ALARMS") && help.contains("RECOVER"))
        XCTAssertFalse(text.contains("RECOVER"))
        XCTAssertNil(PhoneGuide(file: nil))
        XCTAssertNil(PhoneGuide(file: URL(fileURLWithPath: "/dev/null")))
    }

    func testHalfASentenceIsAnsweredWithoutThinking() throws {
        let screen = Observation(jpeg: nil, width: 414, height: 896, elements: [])
        func thinking(_ model: ClaudeModel, unfinished: Bool, effort: String? = nil) throws -> Any? {
            let sent = try ChatCompletionsActionModel.claude(model, apiKey: "k", effort: effort).makeURLRequest(for: .init(instruction: "open", observation: screen, sentenceUnfinished: unfinished))
            return (try JSONSerialization.jsonObject(with: sent.httpBody!) as! [String: Any])["thinking"]
        }
        XCTAssertNotNil(try thinking(.haiku, unfinished: true))
        XCTAssertNil(try thinking(.haiku, unfinished: false))
        XCTAssertNil(try thinking(.haiku, unfinished: true, effort: "max"), "refused by the API")
        XCTAssertNil(try thinking(.opus, unfinished: true), "can't stop thinking")
    }
}
