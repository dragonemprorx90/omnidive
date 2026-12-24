import LiveControl
import XCTest
@preconcurrency import WebRTC
@testable import LiveCall

/// Keeps a call inside this Mac, away from its networks.
private func stayInside(_ factory: RTCPeerConnectionFactory) {
    let options = RTCPeerConnectionFactoryOptions()
    options.ignoreLoopbackNetworkAdapter = false
    options.ignoreWiFiNetworkAdapter = true
    options.ignoreEthernetNetworkAdapter = true
    options.ignoreVPNNetworkAdapter = true
    options.ignoreCellularNetworkAdapter = true
    factory.setOptions(options)
}

private func onlyInside(_ sdp: String) -> String {
    sdp.components(separatedBy: "\r\n").filter { !$0.contains("candidate:") || $0.contains(" 127.0.0.1 ") }.joined(separator: "\r\n")
}

/// Plays OpenAI's side of the call on this Mac: takes the offer, receives the video, sends commands.
private final class FakeService: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate, RTCVideoRenderer, @unchecked Sendable {
    let factory = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory())
    private var peer: RTCPeerConnection!
    private var track: RTCVideoTrack?
    private var channel: RTCDataChannel!
    private let lock = NSLock()
    private var arrivals: [Double] = []
    private var shape = CGSize.zero
    private var replies: [(at: Double, id: String, status: String)] = []
    private(set) var offer = ""
    private(set) var agreed = ""

    var frames: Int { lock.withLock { arrivals.count } }
    var size: CGSize { lock.withLock { shape } }
    var answers: [(at: Double, id: String, status: String)] { lock.withLock { replies } }

    func answer(_ offer: String) async throws -> String {
        self.offer = offer
        stayInside(factory)
        let none = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        peer = factory.peerConnection(with: configuration, constraints: none, delegate: self)
        let settings = RTCDataChannelConfiguration()
        settings.isNegotiated = true
        settings.channelId = 0
        channel = peer.dataChannel(forLabel: "", configuration: settings)
        channel.delegate = self
        try await peer.setRemoteDescription(RTCSessionDescription(type: .offer, sdp: onlyInside(offer)))
        let answer = try await peer.answer(for: none)
        try await peer.setLocalDescription(answer)
        for _ in 0..<150 where peer.iceGatheringState != .complete { try await Task.sleep(for: .milliseconds(20)) }
        agreed = onlyInside(peer.localDescription!.sdp)
        return agreed
    }

    func command(_ id: String, _ body: [String: Any]) {
        let event: [String: Any] = ["type": "computer.commands", "updates": [["op": "ready", "command_id": id, "command": body]]]
        channel.sendData(RTCDataBuffer(data: try! JSONSerialization.data(withJSONObject: event), isBinary: false))
    }

    func hangUp() { peer.close() }

    func peerConnection(_: RTCPeerConnection, didAdd receiver: RTCRtpReceiver, streams _: [RTCMediaStream]) {
        track = receiver.track as? RTCVideoTrack
        track?.add(self)
    }
    func setSize(_ size: CGSize) { lock.withLock { shape = size } }
    func renderFrame(_ frame: RTCVideoFrame?) { lock.withLock { arrivals.append(ProcessInfo.processInfo.systemUptime) } }
    func dataChannelDidChangeState(_: RTCDataChannel) {}
    func dataChannel(_: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        let message = try! JSONSerialization.jsonObject(with: buffer.data) as! [String: Any]
        for one in message["results"] as! [[String: Any]] {
            lock.withLock { replies.append((now, one["command_id"] as! String, one["status"] as! String)) }
        }
    }
    func peerConnection(_: RTCPeerConnection, didChange _: RTCSignalingState) {}
    func peerConnection(_: RTCPeerConnection, didAdd _: RTCMediaStream) {}
    func peerConnection(_: RTCPeerConnection, didRemove _: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_: RTCPeerConnection) {}
    func peerConnection(_: RTCPeerConnection, didChange _: RTCIceConnectionState) {}
    func peerConnection(_: RTCPeerConnection, didChange _: RTCIceGatheringState) {}
    func peerConnection(_: RTCPeerConnection, didGenerate _: RTCIceCandidate) {}
    func peerConnection(_: RTCPeerConnection, didRemove _: [RTCIceCandidate]) {}
    func peerConnection(_: RTCPeerConnection, didOpen _: RTCDataChannel) {}
}

/// Real WebRTC calls between two ends on this Mac.
final class LiveCallTests: XCTestCase {
    private func eventually(_ what: String, within seconds: Double = 10, line: UInt = #line, _ done: () -> Bool) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !done() {
            guard Date() < deadline else { return XCTFail("timed out: \(what)", line: line) }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    func testAWholeCallAndItsSpeed() async throws {
        let service = FakeService(), call = LiveCall()
        stayInside(call.factory)
        // As slow as the runner on an iPhone was measured to be: vendor/VENDORED.md and vendor/iCTRL.
        let phone = FakeLivePhone(delays: (0.15, 0.1, 0.285))
        let began = ProcessInfo.processInfo.systemUptime
        try await call.connect { try await service.answer($0) }
        print("SPEED connected in \(Int((ProcessInfo.processInfo.systemUptime - began) * 1000)) ms")
        XCTAssertTrue(service.agreed.contains("VP8/90000"))
        let video = try XCTUnwrap(service.agreed.components(separatedBy: "m=video").last)
        let first = try XCTUnwrap(video.split(separator: "\r\n").first?.split(separator: " ").dropFirst(2).first)
        XCTAssertTrue(video.contains("a=rtpmap:\(first) VP8/90000"), "both prefer the software encoder")

        let session = LiveSession(phone: phone, line: call, width: 720, height: 1558)
        let run = Task { await session.run() }
        await eventually("video") { service.frames > 0 }
        XCTAssertEqual(service.size, CGSize(width: 720, height: 1558), "small text must stay sharp")
        print("SPEED first picture after \(Int((ProcessInfo.processInfo.systemUptime - began) * 1000)) ms")

        var times: [Int] = []
        for turn in 0..<8 {
            let sent = ProcessInfo.processInfo.systemUptime
            service.command("c\(turn)", ["type": "computer.click", "x": 360.0, "y": 780.0])
            await eventually("answer \(turn)") { service.answers.contains { $0.id == "c\(turn)" } }
            guard let answer = service.answers.first(where: { $0.id == "c\(turn)" }) else { return }
            XCTAssertEqual(answer.status, "succeeded")
            times.append(Int((answer.at - sent) * 1000))
            try await Task.sleep(for: .milliseconds(400))
        }
        print("SPEED command to shown result, ms:", times.sorted(), "median", times.sorted()[times.count / 2])
        XCTAssertEqual(phone.done.count, 8)
        XCTAssertLessThan(times.sorted()[times.count / 2], 1500)

        service.hangUp()
        let end = await run.value
        guard case .lost = end else { return XCTFail("\(end)") }
        call.hangUp()
    }

    func testAServiceThatDoesNotAnswer() async {
        struct Refused: Error {}
        let call = LiveCall()
        stayInside(call.factory)
        do {
            try await call.connect { _ in throw Refused() }
            XCTFail("connected")
        } catch { XCTAssertTrue(error is Refused) }
        call.hangUp()
        call.hangUp()
    }

    /// A minute with a screen that never rests. Run with SOAK=1.
    func testALongCall() async throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SOAK"] == nil, "takes a minute")
        func use() -> (cpu: Double, megabytes: Double) {
            var usage = rusage()
            getrusage(RUSAGE_SELF, &usage)
            var info = task_vm_info_data_t(), size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
            _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size) } }
            return (Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6, Double(info.phys_footprint) / 1_048_576)
        }
        let service = FakeService(), call = LiveCall()
        stayInside(call.factory)
        let phone = FakeLivePhone(delays: (0.15, 0.1, 0.285))
        phone.restless = true
        try await call.connect { try await service.answer($0) }
        let session = LiveSession(phone: phone, line: call, width: 720, height: 1558)
        let run = Task { await session.run() }
        try await Task.sleep(for: .seconds(10))
        let start = use(), frames = service.frames
        for turn in 0..<18 {
            service.command("s\(turn)", ["type": "computer.click", "x": 360.0, "y": 780.0])
            try await Task.sleep(for: .seconds(2.5))
        }
        let end = use()
        print(String(format: "SOAK 45 s: %.1f pictures a second, both ends together %.0f%% of one core, memory %.0f to %.0f MB, answered %d of 18",
                     Double(service.frames - frames) / 45, (end.cpu - start.cpu) / 45 * 100, start.megabytes, end.megabytes, service.answers.count))
        XCTAssertEqual(service.answers.count, 18)
        XCTAssertLessThan(end.megabytes, start.megabytes + 60)
        service.hangUp()
        _ = await run.value
        call.hangUp()
    }
}
