import XCTest
@testable import Stardive

final class OmniDiveTests: XCTestCase {
    func testLiveIsAChoiceOfItsOwn() {
        XCTAssertEqual(ActionChoice(rawValue: "live"), .live)
        XCTAssertEqual(ActionChoice.live.rawValue, "live")
        XCTAssertNil(ActionChoice.live.claude)
    }

    func testSpeedIsCountedPerStepAndKeptShort() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "speed-tests"))
        defaults.removePersistentDomain(forName: "speed-tests")
        let log = SpeedLog(defaults)
        var live = SpeedRun(engine: "Live")
        log.keep(live)
        XCTAssertTrue(log.runs.isEmpty, "nothing was done")
        live.add(thinking: 1, looking: 0.5, touching: 0.5)
        log.keep(live)
        live.add(thinking: 0.4, looking: 0.3, touching: 0.3)
        log.keep(live)
        XCTAssertEqual(log.runs.count, 1, "the same session is replaced")
        var claude = SpeedRun(engine: "Haiku")
        claude.add(thinking: 6, looking: 0, touching: 0, steps: 2)
        log.keep(claude)
        let averages = SpeedLog.averages(log.runs)
        XCTAssertEqual(averages.map(\.engine), ["Live", "Haiku"])
        XCTAssertEqual(averages[0].perStep, 1.5, accuracy: 0.001)
        XCTAssertEqual(averages[1].perStep, 3, accuracy: 0.001)
        for _ in 0..<40 { var run = SpeedRun(engine: "x"); run.add(thinking: 1, looking: 1, touching: 1); log.keep(run) }
        XCTAssertEqual(log.runs.count, SpeedLog.kept)
    }

    func testWhatChatGPTAnswers() throws {
        let good = Data(#"{"transport":{"type":"webrtc","sdp":"v=0"}}"#.utf8)
        XCTAssertEqual(try LiveAccount.answer(status: 201, data: good), "v=0")
        for (status, data) in [(403, good), (429, good), (500, Data()), (200, Data("{}".utf8)), (200, Data("<html>".utf8))] {
            XCTAssertThrowsError(try LiveAccount.answer(status: status, data: data)) { XCTAssertFalse($0.localizedDescription.contains("<")) }
        }
    }

    func testTheFirstEyeIsTheIcon() {
        XCTAssertNil(EyeStyle.named(nil).iconName)
        XCTAssertEqual(EyeStyle.named(nil).id, EyeStyle.first)
        XCTAssertEqual(EyeStyle.named("tenseigan").iconName, "Eye-tenseigan")
    }
}
