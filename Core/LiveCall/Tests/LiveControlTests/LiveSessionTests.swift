import AgentLoop
import StardiveProtocol
import XCTest
@testable import LiveControl

final class LiveSessionTests: XCTestCase {
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [AgentStatus] = []
        var values: [AgentStatus] { lock.withLock { all } }
        func add(_ status: AgentStatus) { lock.withLock { all.append(status) } }
    }

    private struct Rig {
        let phone: FakeLivePhone, line = FakeLine(), session: LiveSession, seen = Seen(), run: Task<LiveEnd, Never>
        init(_ phone: FakeLivePhone = FakeLivePhone(), memory: LongMemory = LongMemory(), confirm: Int = 0, inFront: Bool = false) {
            self.phone = phone
            let session = LiveSession(phone: phone, line: line, width: 360, height: 780, memory: memory, confirmationSeconds: confirm, isInFront: { inFront })
            self.session = session
            let seen = seen
            run = Task { await session.run() }
            Task { for await status in session.statuses { seen.add(status) } }
        }
    }

    private func eventually(_ what: String, within seconds: Double = 5, line: UInt = #line, _ done: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < deadline else { return XCTFail("timed out: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func click(_ x: Double, _ y: Double) -> [String: Any] { ["type": "computer.click", "x": x, "y": y] }

    func testATouchIsAnsweredOnlyAfterItsResultWasShown() async {
        let rig = Rig()
        await eventually("a picture") { rig.line.pictures > 0 }
        let before = rig.line.pictures, began = Date()
        rig.line.command(("1", click(180, 390)))
        await eventually("the answer") { rig.line.results["1"] == "succeeded" }
        XCTAssertEqual(rig.phone.done, ["tap 207,448"])
        XCTAssertGreaterThan(rig.line.pictures, before)
        XCTAssertGreaterThan(Date().timeIntervalSince(began), 0.12)
        rig.run.cancel()
    }

    func testTheSameCommandTwiceTapsOnce() async {
        let rig = Rig()
        rig.line.command(("1", click(180, 390)), ("1", click(180, 390)))
        rig.line.command(("1", click(180, 390)))
        rig.line.command(("2", ["type": "computer.press", "key": "home"]))
        await eventually("the answer") { rig.line.results["2"] != nil }
        XCTAssertEqual(rig.phone.done, ["tap 207,448", "home"])
        rig.run.cancel()
    }

    func testASecondTapDecidedFromTheOldScreenIsRefused() async {
        let rig = Rig()
        rig.line.command(("1", click(180, 390)), ("2", click(10, 390)), ("3", ["type": "computer.text", "text": "[[open:Maps]]"]))
        await eventually("the answers") { rig.line.results.count == 3 }
        XCTAssertEqual(rig.line.results, ["1": "succeeded", "2": "failed", "3": "succeeded"])
        XCTAssertEqual(rig.phone.done, ["tap 207,448", "open Maps"], "opening an app depends on no picture")
        rig.line.command(("4", click(10, 390)))
        await eventually("a new decision") { rig.line.results["4"] == "succeeded" }
        rig.run.cancel()
    }

    func testAFieldItsTextAndReturnGoTogether() async {
        let field = [button(1, "Search", x: 20, y: 100, width: 300, kind: "SearchField")]
        let rig = Rig(FakeLivePhone([field]))
        rig.line.command(("1", click(100, 100)), ("2", ["type": "computer.text", "text": "قهوة"]), ("3", ["type": "computer.press", "key": "enter"]))
        await eventually("the answers") { rig.line.results.count == 3 }
        XCTAssertEqual(rig.phone.done, ["tap 115,114", "type قهوة", "enter"])
        XCTAssertFalse(rig.line.results.values.contains("failed"))
        rig.run.cancel()
    }

    func testKeypadTapsDoNotWaitForPictures() async {
        let keys = (0..<9).map { button($0 + 1, "\($0)", x: Double($0 % 3) * 100, y: 500 + Double($0 / 3) * 100, width: 90, height: 90, kind: "Key") }
        let rig = Rig(FakeLivePhone([keys]))
        await eventually("a picture") { rig.line.pictures > 0 }
        let began = Date()
        rig.line.command(("1", click(20, 450)), ("2", click(110, 450)), ("3", click(200, 450)), ("4", click(20, 540)))
        await eventually("the answers") { rig.line.results.count == 4 }
        XCTAssertEqual(rig.phone.done.count, 4)
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.4)
        rig.run.cancel()
    }

    func testARiskyTapCountsDownAndCanBeCancelled() async {
        let rig = Rig(FakeLivePhone([[button(1, "Send", x: 300, y: 800)]]), confirm: 1)
        rig.line.command(("1", click(287, 714)))
        await eventually("the countdown") { rig.seen.values.contains { $0.phase == .confirming && $0.detail == "Tap Send" } }
        await rig.session.cancelPendingConfirmation()
        await eventually("the answer") { rig.line.results["1"] == "failed" }
        XCTAssertEqual(rig.phone.done, [])
        rig.line.command(("2", click(287, 714)))
        await eventually("the second answer") { rig.line.results["2"] == "succeeded" }
        XCTAssertEqual(rig.phone.done.count, 1)
        rig.run.cancel()
    }

    func testAnAnswerDoesNotWaitBehindATouch() async {
        let rig = Rig(FakeLivePhone(delays: (0.005, 0.005, 0.6)))
        rig.line.command(("1", click(180, 390)))
        rig.line.command(("2", ["type": "computer.ink", "tool": "text1", "text": "Half past nine"]))
        await eventually("the note") { rig.line.results["2"] == "succeeded" }
        XCTAssertNil(rig.line.results["1"])
        await eventually("its status") { rig.seen.values.contains { $0.isReply && $0.detail == "Half past nine" } }
        await eventually("listening again") { rig.seen.values.last?.phase == .listening && rig.line.results["1"] != nil }
        rig.run.cancel()
    }

    func testNothingInOmniDiveItselfIsTouched() async {
        let rig = Rig(inFront: true)
        rig.line.command(("1", click(180, 390)))
        rig.line.command(("2", ["type": "computer.text", "text": "hello"]))
        rig.line.command(("3", ["type": "computer.press", "key": "home"]))
        await eventually("the answers") { rig.line.results.count == 3 }
        XCTAssertEqual(rig.phone.done, ["home"])
        rig.run.cancel()
    }

    func testTheServicesOwnRefusalEndsIt() async {
        let rig = Rig()
        rig.line.say(["type": "computer.safety.started"])
        rig.line.command(("1", click(180, 390)))
        rig.line.say(["type": "computer.safety.finished", "outcome": "blocked"])
        let end = await rig.run.value
        XCTAssertEqual(end, .blocked)
        XCTAssertEqual(rig.phone.done, [])
    }

    func testAStepTheServiceLeavesToTheUserIsNotDone() async {
        let rig = Rig()
        rig.line.command(("1", ["type": "computer.confirm"]))
        await eventually("the answer") { rig.line.results["1"] == "failed" }
        XCTAssertEqual(rig.phone.done, [])
        rig.run.cancel()
    }

    func testEndings() async {
        var rig = Rig()
        rig.line.command(("1", ["type": "computer.hangup"]))
        var end = await rig.run.value
        XCTAssertEqual(end, .hungUp)
        rig = Rig()
        rig.line.say(["type": "error", "error": ["code": "usage_limit_reached"]])
        end = await rig.run.value
        XCTAssertEqual(end, .lost("ChatGPT reported: usage_limit_reached."))
        rig = Rig()
        rig.line.input.finish()
        end = await rig.run.value
        XCTAssertEqual(end, .lost("The live connection closed."))
        let phone = FakeLivePhone()
        phone.pictureFails = true
        rig = Rig(phone)
        end = await rig.run.value
        guard case .lost(let why) = end else { return XCTFail() }
        XCTAssertTrue(why.contains("runner"))
    }

    func testAnAppThatIsMissingIsReportedAndTheSessionGoesOn() async {
        let rig = Rig()
        rig.line.command(("1", ["type": "computer.text", "text": "[[open:Missing]]"]))
        rig.line.command(("2", ["type": "computer.press", "key": "home"]))
        await eventually("the answers") { rig.line.results.count == 2 }
        XCTAssertEqual(rig.line.results, ["1": "failed", "2": "succeeded"])
        rig.run.cancel()
    }

    func testAScreenThatAlwaysMovesIsNotWaitedFor() async {
        let phone = FakeLivePhone()
        phone.restless = true
        let rig = Rig(phone)
        try? await Task.sleep(for: .milliseconds(700))
        let began = Date()
        rig.line.command(("1", click(180, 390)))
        await eventually("the answer") { rig.line.results["1"] == "succeeded" }
        XCTAssertLessThan(Date().timeIntervalSince(began), 1)
        rig.run.cancel()
    }

    func testAFactIsKept() async {
        let memory = LongMemory()
        let rig = Rig(memory: memory)
        rig.line.command(("1", ["type": "computer.text", "text": "[[remember:Likes tea]]"]), ("2", ["type": "computer.text", "text": "[[remember:My password is 1234]]"]))
        await eventually("the answers") { rig.line.results.count == 2 }
        XCTAssertEqual(memory.facts, ["Likes tea"])
        XCTAssertEqual(rig.line.results["2"], "failed")
        XCTAssertTrue(LiveInstructions.text(width: 1, height: 1, memory: memory).contains("Likes tea"))
        rig.run.cancel()
    }

    func testWhilePausedNothingIsShownOrTouched() async {
        let rig = Rig()
        await eventually("a picture") { rig.line.pictures > 0 }
        await rig.session.pause(true)
        let before = rig.line.pictures
        rig.line.command(("1", click(180, 390)))
        await eventually("the answer") { rig.line.results["1"] == "failed" }
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(rig.line.pictures, before)
        XCTAssertEqual(rig.phone.done, [])
        rig.run.cancel()
    }

    func testAStillScreenCostsFewPictures() async {
        let rig = Rig()
        try? await Task.sleep(for: .seconds(2.2))
        let before = rig.line.pictures
        XCTAssertGreaterThan(before, 5, "repeated while the far end sets up")
        try? await Task.sleep(for: .seconds(2.2))
        XCTAssertLessThanOrEqual(rig.line.pictures - before, 3)
        XCTAssertGreaterThanOrEqual(rig.line.pictures - before, 1)
        rig.run.cancel()
    }

    func testASidewaysScreenIsSaidOnceAndTouchesFail() async {
        let phone = FakeLivePhone()
        phone.isSideways = true
        let rig = Rig(phone)
        try? await Task.sleep(for: .seconds(3.5))
        XCTAssertEqual(rig.seen.values.filter { $0.detail.contains("upright") }.count, 1)
        XCTAssertEqual(rig.line.pictures, 0)
        phone.isSideways = false
        await eventually("a picture again") { rig.line.pictures > 0 }
        rig.run.cancel()
    }

    func testAForgottenCallEndsByItself() async {
        let line = FakeLine(), session = LiveSession(phone: FakeLivePhone(), line: line, width: 360, height: 780, idleLimit: 0.8)
        let began = Date(), run = Task { await session.run() }
        try? await Task.sleep(for: .milliseconds(500))
        line.command(("1", ["type": "computer.ink", "tool": "text1", "text": "hi"]))
        let end = await run.value
        XCTAssertEqual(end, .idle)
        XCTAssertGreaterThan(Date().timeIntervalSince(began), 1.2, "a command counts as use")
    }
}
