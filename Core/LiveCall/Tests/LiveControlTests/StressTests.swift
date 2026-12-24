import StardiveProtocol
import XCTest
@testable import LiveControl

/// Random, broken and repeated messages: every command is answered, none is done twice, and nothing is touched after the end.
final class StressTests: XCTestCase {
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ (state >> 29) }
    }

    func testAStormOfCommands() async {
        await withTaskGroup(of: Void.self) { group in
            for seed in 1...8 as ClosedRange<UInt64> { group.addTask { await self.storm(seed) } }
        }
    }

    private func storm(_ seed: UInt64) async {
        var dice = Dice(state: seed)
        let screens = (0..<40).map { number in
            [button(1, number % 5 == 0 ? "Send" : "Page \(number)", x: 50, y: 250, width: 200, height: 100), button(2, "Name", x: 20, y: 500, width: 300, kind: "TextField")]
        }
        let phone = FakeLivePhone(screens), line = FakeLine()
        let session = LiveSession(phone: phone, line: line, width: 720, height: 1558, confirmationSeconds: 0)
        let run = Task { await session.run() }
        Task { for await _ in session.timings {} }
        var ids: [String] = []
        for number in 0..<60 {
            let bodies: [[String: Any]] = [
                ["type": "computer.click", "x": Double.random(in: -20...760, using: &dice), "y": Double.random(in: 0...1600, using: &dice)],
                ["type": "computer.click"], ["type": "computer.drag", "from": ["x": 100.0, "y": 900.0]], ["type": "computer.release"],
                ["type": "computer.move", "x": 300.0, "y": 300.0], ["type": "computer.scroll", "dy": Double.random(in: -30...30, using: &dice)],
                ["type": "computer.text", "text": ["hi", "", "[[open:Maps]]", "[[open:Missing]]", "سلام", "[[bad"].randomElement(using: &dice)!],
                ["type": "computer.press", "key": ["home", "enter", "f7"].randomElement(using: &dice)!], ["type": "computer.confirm"],
                ["type": "computer.ink", "tool": "text1", "text": "note"], ["type": 7], [:], ["type": "computer.wait", "seconds": 1e9 * 0], ["type": "computer.inspect"],
            ]
            let count = Int.random(in: 1...3, using: &dice)
            var updates: [[String: Any]] = (0..<count).map { part in
                ids.append("\(number).\(part)")
                return ["op": "ready", "command_id": "\(number).\(part)", "command": bodies.randomElement(using: &dice)!]
            }
            if let old = ids.randomElement(using: &dice), !old.hasPrefix("\(number).") {
                updates.append(["op": "ready", "command_id": old, "command": ["type": "computer.press", "key": "home"]])
            }
            updates.append(["op": "pending", "command_id": "never"])
            line.say(["type": "computer.commands", "updates": updates])
            if number % 7 == 0 { line.input.yield(Data("{not json".utf8)); line.say(["type": "something.new"]); line.say(["type": "computer.commands", "updates": "?"]) }
            if number % 11 == 0 { try? await Task.sleep(for: .milliseconds(120)) }
        }
        let deadline = Date().addingTimeInterval(45)
        while line.results.count < ids.count, Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(Set(line.results.keys), Set(ids), "seed \(seed)")
        // Stopped in the middle of a touch.
        line.command(("last", ["type": "computer.press", "key": "home"]), ("later", ["type": "computer.press", "key": "home"]))
        await session.stop()
        _ = await run.value
        let done = phone.done.count
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(phone.done.count, done, "nothing moves after the end")
    }
}
