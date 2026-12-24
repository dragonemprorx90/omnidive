import StardiveProtocol
import XCTest
@testable import LiveControl

final class LiveCursorTests: XCTestCase {
    private var cursor = LiveCursor(width: 720, height: 1560)

    private func step(_ command: [String: Any], now: Double = 0) throws -> LiveStep { try cursor.decode(command, now: now) }

    func testClicks() throws {
        XCTAssertEqual(try step(["type": "computer.click", "x": 360.0, "y": 780.0]), .tap(Spot(0.5, 0.5), times: 1))
        XCTAssertEqual(try step(["type": "computer.click", "count": 2]), .tap(Spot(0.5, 0.5), times: 2), "stays where the cursor is")
        XCTAssertEqual(try step(["type": "computer.click", "x": ["relative": -180.0], "y": ["absolute": 0.0], "button": "right"]), .hold(Spot(0.25, 0), seconds: 1))
        for bad in [["x": 720.0, "y": 1.0], ["x": -1.0, "y": 1.0], ["x": Double.nan, "y": 1.0], ["x": 1.0, "y": 1.0, "count": 9]] as [[String: Any]] {
            XCTAssertThrowsError(try step(bad.merging(["type": "computer.click"]) { a, _ in a }))
        }
        var fresh = LiveCursor(width: 720, height: 1560)
        XCTAssertThrowsError(try fresh.decode(["type": "computer.click"], now: 0), "nowhere to click yet")
    }

    func testAHeldButtonBecomesOneDrag() throws {
        XCTAssertEqual(try step(["type": "computer.drag", "from": ["x": 72.0, "y": 156.0]], now: 10), .nothing)
        XCTAssertEqual(try step(["type": "computer.move", "x": 360.0, "y": 780.0], now: 10.6), .nothing)
        XCTAssertEqual(try step(["type": "computer.wait", "seconds": 0.1], now: 11), .wait(0.1))
        guard case .drag(let path, let rest) = try step(["type": "computer.release"], now: 12) else { return XCTFail("no drag") }
        XCTAssertEqual(path, [Spot(0.1, 0.1), Spot(0.5, 0.5)])
        XCTAssertEqual(rest, 0.6, accuracy: 0.001)
        XCTAssertFalse(cursor.isPressed)
    }

    func testAButtonHeldInPlaceIsALongPressOrATap() throws {
        _ = try step(["type": "computer.hold", "button": "left", "from": ["x": 360.0, "y": 780.0]], now: 1)
        XCTAssertEqual(try step(["type": "computer.release"], now: 2), .hold(Spot(0.5, 0.5), seconds: 1))
        _ = try step(["type": "computer.hold", "button": "left"], now: 3)
        XCTAssertEqual(try step(["type": "computer.release"], now: 3.1), .tap(Spot(0.5, 0.5), times: 1))
    }

    func testAnUnfinishedDragIsDropped() throws {
        _ = try step(["type": "computer.drag", "from": ["x": 72.0, "y": 156.0]])
        XCTAssertThrowsError(try step(["type": "computer.text", "text": "hi"]))
        XCTAssertFalse(cursor.isPressed)
    }

    func testTextInAnyLanguageAndRequestsToOmniDive() throws {
        XCTAssertEqual(try step(["type": "computer.text", "text": "مرحبا، كيف حالك؟"]), .type("مرحبا، كيف حالك؟"))
        XCTAssertEqual(try step(["type": "computer.text", "text": "[[open:WhatsApp]]"]), .open("WhatsApp"))
        XCTAssertEqual(try step(["type": "computer.text", "text": "[[open:https://a.com/?q=1:2]]"]), .open("https://a.com/?q=1:2"))
        XCTAssertEqual(try step(["type": "computer.text", "text": "[[Remember: Likes tea ]]"]), .remember("Likes tea"))
        for bad in ["", "[[open:]]", "[[erase:all]]", "[[open:Maps", String(repeating: "a", count: 2001)] {
            XCTAssertThrowsError(try step(["type": "computer.text", "text": bad]), bad)
        }
    }

    func testKeysAndScrolls() throws {
        XCTAssertEqual(try step(["type": "computer.press", "key": "Home"]), .home)
        XCTAssertEqual(try step(["type": "computer.hotkey", "name": "spotlight"]), .search)
        XCTAssertEqual(try step(["type": "computer.press", "key": "return"]), .enter)
        XCTAssertEqual(try step(["type": "computer.press", "character": "ب"]), .type("ب"))
        XCTAssertThrowsError(try step(["type": "computer.hotkey", "keys": ["cmd", "q"]]))
        XCTAssertThrowsError(try step(["type": "computer.press", "key": "a", "modifiers": ["cmd"]]))
        XCTAssertEqual(try step(["type": "computer.scroll", "dy": -8.0]), .scroll(0.25))
        XCTAssertEqual(try step(["type": "computer.scroll", "dy": 20.0]), .scroll(-0.6))
        XCTAssertEqual(try step(["type": "computer.scroll", "dx": -5.0]), .drag([Spot(0.8, 0.5), Spot(0.2, 0.5)], rest: 0))
        XCTAssertThrowsError(try step(["type": "computer.scroll"]))
    }

    func testNotes() throws {
        XCTAssertEqual(try step(["type": "computer.ink", "ink": ["tool": "text1", "text": " 31 degrees\u{7} "]]), .reply("31 degrees"))
        XCTAssertEqual(try step(["type": "computer.ink", "tool": "text1", "text": "[help] Which Ali?"]), .help("Which Ali?"))
        XCTAssertEqual(try step(["type": "computer.ink", "tool": "text1", "text": "[done] opened"]), .silent)
        XCTAssertThrowsError(try step(["type": "computer.ink", "tool": "pen"]))
    }

    func testANearMissLandsOnTheControlMeant() {
        let screen = Observation(jpeg: nil, width: 414, height: 896, elements: [
            button(1, "Back", x: 10, y: 50, width: 30, height: 30), button(2, "Ali", x: 0, y: 200, width: 414, height: 70, kind: "Cell"),
            button(3, "A", x: 100, y: 500, width: 20, height: 20), button(4, "B", x: 140, y: 500, width: 20, height: 20),
        ])
        func aim(_ x: Double, _ y: Double) -> [Double] { let p = LiveAim.corrected(x: x, y: y, on: screen); return [p.x, p.y] }
        XCTAssertEqual(aim(46, 60), [25, 65], "beside the button")
        XCTAssertEqual(aim(12, 52), [12, 52], "already on it")
        XCTAssertEqual(aim(380, 210), [380, 210], "a row stays where it was tapped, it may hold a switch")
        XCTAssertEqual(aim(130, 510), [130, 510], "between two: no guessing")
        XCTAssertEqual(aim(200, 700), [200, 700], "nothing near")
    }

    func testPathsFitTheRunner() {
        let screen = Observation(jpeg: nil, width: 414, height: 896, elements: [])
        for (spots, rest) in [([Spot(0.1, 0.1), Spot(0.9, 0.9)], 2.0), ([Spot(0.5, 0.5)], 1.0), ((0..<200).map { Spot(Double($0) / 200, 0.5) }, 0)] as [([Spot], Double)] {
            let path = LiveAim.path(spots, rest: rest, on: screen)
            XCTAssertTrue((2...64).contains(path.points.count), "\(path.points.count)")
            XCTAssertTrue((0.1...10).contains(path.seconds))
            XCTAssertEqual(path.points.last!.x, spots.last!.x * 414, accuracy: 0.01)
        }
    }
}
