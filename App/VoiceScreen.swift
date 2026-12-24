import AVFoundation
import SwiftUI

/// Covers the app while a session runs: the orb or the camera, what was heard or answered, and Stop.
struct VoiceScreen: View {
    @EnvironmentObject private var session: SessionController
    @Environment(\.theme) private var theme
    @ObservedObject private var camera = SessionController.shared.camera
    @Environment(\.scenePhase) private var scene
    @State private var offersIsolation = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Orb(view: session.eyeScreen.view)
                .ignoresSafeArea()
                .accessibilityHidden(true)
            if camera.isOn {
                CameraPreview(session: camera.session)
                    .overlay {
                        LinearGradient(stops: [.init(color: .black.opacity(0.7), location: 0), .init(color: .clear, location: 0.2),
                                               .init(color: .clear, location: 0.55), .init(color: .black.opacity(0.85), location: 0.85)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .ignoresSafeArea()
                    .accessibilityLabel("Camera")
                    .transition(.opacity)
            }
            VStack(spacing: 12) {
                Text(session.countdown.map { "\(session.label) \($0)" } ?? session.label)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.25), value: session.label)
                    .font(.title2.weight(.semibold))
                    .padding(.top, 40)
                    .arrives(1)
                if offersIsolation {
                    Button("Block background noise", systemImage: "person.wave.2") { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .background(.white.opacity(0.15), in: Capsule())
                        .buttonStyle(PressStyle())
                        .accessibilityHint("Opens Control Center. Choose Voice Isolation.")
                        .accessibilityIdentifier("voice-isolation")
                }
                Spacer()
                if camera.isOn {
                    LiveEye(eye: session.eye)
                        .frame(width: 90, height: 90)
                        .clipShape(Circle())
                        .accessibilityHidden(true)
                }
                Text(prompt)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.2), value: prompt)
                    .font(.title3)
                    .foregroundStyle(camera.isOn ? .primary : .secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(.horizontal, 28)
                    .arrives(2)
                HStack(spacing: 28) {
                    round(camera.isOn ? "Turn camera off" : "Show it something", camera.isOn ? "camera.fill" : "camera", lit: camera.isOn) {
                        Task { await camera.toggle() }
                    }
                    // The live call has room for one picture, the screen.
                    .disabled(!session.isRunning || session.isLive)
                    .opacity(session.isLive ? 0 : 1)
                    .accessibilityHidden(session.isLive)
                    .accessibilityIdentifier("camera")
                    round("Stop", "xmark") { Task { await session.stop() } }
                        .disabled(session.isStopping)
                        .accessibilityIdentifier("talk-button")
                    // Keeps Stop in the middle while it is hidden.
                    round("Switch camera", "arrow.triangle.2.circlepath.camera") { camera.flip() }
                        .opacity(camera.isOn ? 1 : 0)
                        .disabled(!camera.isOn)
                        .accessibilityHidden(!camera.isOn)
                }
                .padding(.vertical, 28)
                .arrives(3)
            }
        }
        // Checked again on the way back from Control Center.
        .task(id: "\(scene) \(session.isRunning)") { offersIsolation = session.canIsolateVoice }
        .overlay(alignment: .topTrailing) {
            if camera.isOn, !camera.isFront {
                Button(camera.isLit ? "Turn light off" : "Turn light on", systemImage: camera.isLit ? "flashlight.on.fill" : "flashlight.off.fill") { camera.toggleLight() }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(.black.opacity(0.35), in: Circle())
                    .buttonStyle(PressStyle())
                    .padding(.top, 30)
                    .padding(.trailing, 20)
                    .accessibilityIdentifier("light")
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: camera.isOn)
    }

    private var prompt: String {
        if !camera.problem.isEmpty { return camera.problem }
        if !session.heard.isEmpty { return session.heard }
        if session.isLive { return "Say what you want done. You can interrupt any time." }
        return camera.isOn ? "Ask about what you see." : "Say what you want done, or “open your eyes”."
    }

    private func round(_ title: String, _ icon: String, lit: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .font(.title2.weight(.semibold))
                .foregroundStyle(lit ? theme.ink : .white)
                .frame(width: 68, height: 68)
                .background(lit ? AnyShapeStyle(theme.accent) : AnyShapeStyle(.black.opacity(0.35)), in: Circle())
                .background(.white.opacity(0.15), in: Circle())
        }
        .buttonStyle(PressStyle())
    }

    private struct Orb: UIViewRepresentable {
        let view: UIView
        func makeUIView(context: Context) -> UIView {
            // The session's one view moves here; a container keeps SwiftUI from owning it.
            let container = UIView()
            view.frame = container.bounds
            view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(view)
            return container
        }
        func updateUIView(_: UIView, context: Context) {}
    }
}
