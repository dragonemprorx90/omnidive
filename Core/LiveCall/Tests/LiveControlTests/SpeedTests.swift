import AgentLoop
import StardiveProtocol
import XCTest
@testable import LiveControl

/// The same three taps with each engine, on a phone as slow as the runner was measured to be. The model
/// answers at once in both, so what is left is each engine's own time a step.
final class SpeedTests: XCTestCase {
    private struct InstantModel: ActionModel {
        let name = "instant"
        func actions(for request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error> {
            AsyncThrowingStream { output in
                output.yield(.action(request.history.count < 3 ? .tapPoint(x: 100, y: 300) : .done(summary: "ok")))
                output.yield(.finished(ModelTiming(firstTokenMs: 0, firstActionMs: 0, totalMs: 0)))
                output.finish()
            }
        }
    }

    /// Lists a new button after each touch, so that the taps are seen to do something.
    private func phone() -> FakeLivePhone {
        FakeLivePhone((0..<9).map { [button(1, "Page \($0)", x: 50, y: 250, width: 200, height: 100)] }, delays: (0.15, 0.1, 0.285))
    }

    /// As slow as an iPhone XR seems to be at reading its controls, and a model that needs 1.5 s.
    func testTimeAStepOnAnOldPhone() async {
        struct SlowModel: ActionModel {
            let name = "slow"
            func actions(for request: ModelRequest) -> AsyncThrowingStream<ModelEvent, Error> {
                AsyncThrowingStream { output in
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        for try await event in InstantModel().actions(for: request) { output.yield(event) }
                        output.finish()
                    }
                }
            }
        }
        func run(quick: Bool) async -> (seconds: Double, reads: Int) {
            let phone = FakeLivePhone((0..<9).map { [button(1, "Page \($0)", x: 50, y: 250, width: 200, height: 100)] }, delays: (0.15, 1.2, 0.285))
            phone.hasGlimpse = quick
            let loop = AgentLoop(phone: phone, model: SlowModel())
            Task { for await _ in loop.statuses {} }
            await loop.handle(utterance: "Tap three times")
            for await metrics in loop.metrics { return (metrics.totalTime / 3, phone.reads) }
            return (0, 0)
        }
        async let before = run(quick: false), after = run(quick: true)
        let (old, new) = await (before, after)
        print(String(format: "SPEED an old phone, a step with 1.5 s of thinking: before %.1f s and %d reads in all, now %.1f s and %d", old.seconds, old.reads, new.seconds, new.reads))
        XCTAssertLessThan(new.seconds, old.seconds * 0.75)
    }

    func testTimeAStep() async {
        let slow = phone(), loop = AgentLoop(phone: slow, model: InstantModel())
        Task { for await _ in loop.statuses {} }
        await loop.handle(utterance: "Tap three times")
        var classic = 0.0
        for await metrics in loop.metrics {
            classic = metrics.totalTime / 3
            XCTAssertEqual(metrics.outcome, .done)
            break
        }
        XCTAssertEqual(slow.done.count, 3)

        let line = FakeLine(), live = phone(), session = LiveSession(phone: live, line: line, width: 720, height: 1558)
        let run = Task { await session.run() }
        while line.pictures == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        let began = Date()
        for turn in 0..<3 {
            line.command(("\(turn)", ["type": "computer.click", "x": 174.0, "y": 522.0]))
            while line.results["\(turn)"] == nil { try? await Task.sleep(for: .milliseconds(2)) }
        }
        let called = Date().timeIntervalSince(began) / 3
        run.cancel()
        XCTAssertEqual(live.done.count, 3)
        print(String(format: "SPEED a step without the model: text engine %.2f s, live %.2f s", classic, called))
        XCTAssertLessThan(called, 1.2)
        XCTAssertLessThan(classic, 1.5)
    }

    /// A phone whose screen starts to change only some time after a touch, as a slow app does.
    private final class LatePhone: PhoneControl, @unchecked Sendable {
        let changesAt: Date
        init(after seconds: Double) { changesAt = Date().addingTimeInterval(seconds) }
        func observe(includeImage: Bool) async throws -> Observation {
            let label = Date() < changesAt ? "Old" : "New"
            try await Task.sleep(for: .seconds(includeImage ? 0.25 : 0.1))
            return Observation(jpeg: nil, width: 414, height: 896, elements: [button(1, label, x: 0, y: 0)])
        }
        func perform(_ action: Action, decidedFrom observation: Observation) async throws {}
    }

    func testAScreenThatChangesLateIsStillSeen() async throws {
        for delay in [0.0, 0.1, 0.2, 0.28] {
            let seen = try await ElementListSettling().settledLook(phone: LatePhone(after: delay), clock: SystemClock())
            XCTAssertEqual(seen.elements[0].label, "New", "changed after \(delay) s")
        }
    }
}
