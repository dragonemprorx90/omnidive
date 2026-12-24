import AgentLoop
import AVFoundation
import LiveCall
import LiveControl
import RunnerClient
import StardiveProtocol
import UIKit

extension RunnerClient: @retroactive LivePhone {}

/// The live call and what it does to the phone, for `SessionController`.
@MainActor
final class LiveEngine {
    let call = LiveCall()
    let session: LiveSession
    private var loud = 0
    private(set) var isPaused = false

    /// Connects. Nothing is heard or shown before `listen()`.
    init(phone: RunnerClient, log: SessionLog, account: LiveAccount, memory: LongMemory, confirmationSeconds: Int) async throws {
        try Self.takeAudio()
        let screen = try await phone.call("device_info")
        guard let across = screen["point_width"]?.doubleValue, let down = screen["point_height"]?.doubleValue, across > 0, down > across else {
            throw LiveAccountError("Hold the iPhone upright, then try again.")
        }
        let width = 720, height = Int((360 * down / across).rounded()) * 2
        session = LiveSession(phone: LoggedLivePhone(phone: phone, log: log), line: call, width: width, height: height, memory: memory,
                              confirmationSeconds: confirmationSeconds,
                              isInFront: { await MainActor.run { UIApplication.shared.applicationState == .active } })
        let instructions = LiveInstructions.text(width: width, height: height, memory: memory)
        do {
            try await call.connect { try await account.answer($0, width: width, height: height, instructions: instructions) }
        } catch {
            call.hangUp()
            throw error
        }
    }

    static func takeAudio() throws {
        let audio = AVAudioSession.sharedInstance()
        // Mixing keeps other apps' audio playing while we listen.
        try audio.setCategory(.playAndRecord, mode: .default, options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        try? audio.setPreferredSampleRate(48_000)
        try audio.setActive(true)
    }

    func listen() throws {
        try Self.takeAudio()
        guard call.listen(true) else { throw LiveAccountError("The microphone didn’t start.") }
        isPaused = false
        Task { await session.pause(false) }
    }

    func pause() {
        isPaused = true
        call.listen(false)
        Task { await session.pause(true) }
    }

    /// Ten times a second. Speaking during a countdown stops it, as with Claude: the live model
    /// hears the words too late for that.
    func hears(_ level: Float, countingDown: Bool) {
        loud = countingDown && level >= 0.6 ? loud + 1 : 0
        if loud == 3 { Task { await session.cancelPendingConfirmation() } }
    }

    func end() async {
        await session.stop()
        call.hangUp()
    }
}

/// Records how long each request to the phone took, like `LoggedPhone`.
private struct LoggedLivePhone: LivePhone {
    let phone: RunnerClient
    let log: SessionLog

    func picture() async throws -> Data { try await phone.picture() }

    func trace(_ points: [(x: Double, y: Double)], seconds: Double) async throws {
        try await timed("finger path") { try await phone.trace(points, seconds: seconds) }
    }

    func observe(includeImage: Bool) async throws -> Observation { try await phone.observe(includeImage: includeImage) }

    func perform(_ action: Action, decidedFrom observation: Observation) async throws {
        log.recordTap(action, on: observation)
        try await timed(action.isTap ? "tap" : "action") { try await phone.perform(action, decidedFrom: observation) }
    }

    func perform(taps: [Action], decidedFrom observation: Observation) async throws {
        try await timed("\(taps.count) taps") { try await phone.perform(taps: taps, decidedFrom: observation) }
    }

    private func timed(_ what: String, _ request: () async throws -> Void) async throws {
        let began = Date()
        do {
            try await request()
            log.add("  live: \(what) took \(Int(Date().timeIntervalSince(began) * 1000)) ms")
        } catch {
            log.add("  live: \(what) failed: \(error)")
            throw error
        }
    }
}
