// Part of OmniDive (2026). The shape of the call (a microphone track, a screen track and data channel 0
// for commands) follows Skydive for iOS (JuanQuenga/skydive-ios, Apache-2.0), Examples/CellUseDemo/GlideLive.swift.
import Foundation
import LiveAudio
import LiveControl
@preconcurrency import WebRTC

/// One WebRTC call to the live model.
public final class LiveCall: NSObject, LiveLine, @unchecked Sendable {
    public enum Failure: LocalizedError {
        case unavailable(String)
        public var errorDescription: String? {
            switch self { case .unavailable(let what): what }
        }
    }

    private static let started: Void = { RTCInitializeSSL() }()

    public let messages: AsyncStream<Data>
    private let output: AsyncStream<Data>.Continuation
    let factory: RTCPeerConnectionFactory
    private let source: RTCVideoSource
    private let capturer: RTCVideoCapturer
    private var peer: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var microphone: RTCAudioTrack?
    private let lock = NSLock()
    private var isClosed = false
    private var silence: Task<Void, Never>?

    /// How long the network may be gone before the call counts as lost.
    static let patience = 8.0

    #if os(iOS)
    private let device = LiveMicrophone()
    #endif

    override public init() {
        _ = Self.started
        (messages, output) = AsyncStream.makeStream(bufferingPolicy: .bufferingOldest(512))
        // iOS takes the hardware video encoder away from an app in the background, and there is where this
        // one works. VP8 is encoded in software, so it goes on.
        #if os(iOS)
        factory = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory(), audioDevice: device)
        #else
        factory = RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory())
        #endif
        source = factory.videoSource(forScreenCast: true)
        capturer = RTCVideoCapturer(delegate: source)
        super.init()
    }

    deinit { hangUp() }

    /// - Parameter exchange: takes this side's description of the call and returns the other's.
    public func connect(exchange: (String) async throws -> String) async throws {
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        let configuration = RTCConfiguration()
        configuration.sdpSemantics = .unifiedPlan
        guard let peer = factory.peerConnection(with: configuration, constraints: constraints, delegate: self) else {
            throw Failure.unavailable("The live call could not start.")
        }
        self.peer = peer
        #if os(iOS)
        let microphone = factory.audioTrack(withTrackId: "microphone")
        microphone.isEnabled = false
        self.microphone = microphone
        guard peer.add(microphone, streamIds: ["omnidive"]) != nil else { throw Failure.unavailable("The microphone could not join the call.") }
        #endif
        let sending = RTCRtpTransceiverInit()
        sending.direction = .sendOnly
        guard let screen = peer.addTransceiver(with: factory.videoTrack(with: source, trackId: "screen"), init: sending) else {
            throw Failure.unavailable("The screen could not join the call.")
        }
        // All stay on offer, so a side that can't do VP8 still picks one it can.
        let codecs = factory.rtpSenderCapabilities(forKind: kRTCMediaStreamTrackKindVideo).codecs
        let ordered = codecs.filter { $0.mimeType.lowercased() == "video/vp8" } + codecs.filter { $0.mimeType.lowercased() != "video/vp8" }
        try? screen.setCodecPreferences(ordered, error: ())
        let settings = RTCDataChannelConfiguration()
        settings.isNegotiated = true
        settings.channelId = 0
        settings.isOrdered = true
        guard let channel = peer.dataChannel(forLabel: "", configuration: settings) else { throw Failure.unavailable("The live call has no command channel.") }
        self.channel = channel
        channel.delegate = self

        let offer = try await peer.offer(for: constraints)
        try await peer.setLocalDescription(offer)
        try await wait(upTo: 3) { peer.iceGatheringState == .complete }
        let answer = try await exchange(peer.localDescription?.sdp ?? offer.sdp)
        try Task.checkCancellation()
        try await peer.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: answer))
        try await wait(upTo: 15) { channel.readyState == .open }
        guard channel.readyState == .open else { throw Failure.unavailable("The live call did not connect. Check the internet connection.") }
        // Small text matters more than smooth movement.
        let parameters = screen.sender.parameters
        parameters.degradationPreference = NSNumber(value: RTCDegradationPreference.maintainResolution.rawValue)
        screen.sender.parameters = parameters
    }

    private func wait(upTo seconds: Double, until done: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !done(), ProcessInfo.processInfo.systemUptime < deadline { try await Task.sleep(for: .milliseconds(15)) }
    }

    // MARK: - Microphone

    /// Starts or stops the microphone itself, not just the track. False when iOS gave none.
    @discardableResult
    public func listen(_ on: Bool) -> Bool {
        microphone?.isEnabled = on
        #if os(iOS)
        if on { return device.startCapture() }
        device.stopCapture()
        #endif
        return true
    }

    /// How loud the latest 20 ms were, 0...1, in eight steps from a quiet room to loud speech.
    public var level: Float {
        #if os(iOS)
        Float(device.waveformSnapshot & 15) / 8
        #else
        0
        #endif
    }

    /// Audio frames recorded so far: a number that stands still means the microphone stopped.
    public var recorded: UInt {
        #if os(iOS)
        device.inputFrames
        #else
        0
        #endif
    }

    // MARK: - LiveLine

    public func send(_ message: Data) -> Bool {
        channel?.sendData(RTCDataBuffer(data: message, isBinary: false)) ?? false
    }

    public func show(_ picture: LivePicture) {
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: picture.pixels), rotation: ._0,
                                  timeStampNs: Int64(ProcessInfo.processInfo.systemUptime * 1_000_000_000))
        source.capturer(capturer, didCapture: frame)
    }

    public func hangUp() {
        guard lock.withLock({ defer { isClosed = true }; return !isClosed }) else { return }
        silence?.cancel()
        listen(false)
        output.finish()
        channel?.delegate = nil
        channel?.close()
        peer?.close()
    }
}

extension LiveCall: RTCDataChannelDelegate {
    public func dataChannelDidChangeState(_ channel: RTCDataChannel) {
        if channel.readyState == .closed { output.finish() }
    }

    public func dataChannel(_ channel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        // A lost command would leave the model waiting for its answer.
        if case .dropped = output.yield(buffer.data) { output.finish() }
    }
}

extension LiveCall: RTCPeerConnectionDelegate {
    public func peerConnection(_ peer: RTCPeerConnection, didChange state: RTCPeerConnectionState) {
        silence?.cancel()
        switch state {
        case .failed, .closed: output.finish()
        case .disconnected:
            // Often back in a moment, as when Wi-Fi changes to mobile data.
            silence = Task { [output] in
                try? await Task.sleep(for: .seconds(Self.patience))
                if !Task.isCancelled { output.finish() }
            }
        default: break
        }
    }

    public func peerConnection(_: RTCPeerConnection, didChange _: RTCSignalingState) {}
    public func peerConnection(_: RTCPeerConnection, didAdd _: RTCMediaStream) {}
    public func peerConnection(_: RTCPeerConnection, didRemove _: RTCMediaStream) {}
    public func peerConnectionShouldNegotiate(_: RTCPeerConnection) {}
    public func peerConnection(_: RTCPeerConnection, didChange _: RTCIceConnectionState) {}
    public func peerConnection(_: RTCPeerConnection, didChange _: RTCIceGatheringState) {}
    public func peerConnection(_: RTCPeerConnection, didGenerate _: RTCIceCandidate) {}
    public func peerConnection(_: RTCPeerConnection, didRemove _: [RTCIceCandidate]) {}
    public func peerConnection(_: RTCPeerConnection, didOpen _: RTCDataChannel) {}
}
