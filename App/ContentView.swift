// Modified by the OmniDive project (2026) from DanielOu1208/stardive.
import SonioxSpeech
import SwiftUI

struct ContentView: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var session: SessionController
    @State private var showingSettings = false
    @Environment(\.still) private var still
    @Environment(\.scenePhase) private var scene
    @State private var setup: [String]?
    @State private var checks = 0
    @AppStorage(QuickCommands.setting) private var quick = QuickCommands(rawValue: "")

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 6) {
                LiveEye(eye: session.eye)
                    .mask(RadialGradient(stops: [.init(color: .black, location: 0.7), .init(color: .clear, location: 1)], center: .center, startRadius: 0, endRadius: 115))
                    .frame(width: 230, height: 230)
                    .padding(-36)
                    .id(session.eye.id)
                    .transition(.scale(scale: 0.6).combined(with: .opacity))
                    .arrives(0)
                Text("OmniDive")
                    .font(.largeTitle.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .trailing) {
                        Button("Settings", systemImage: "gearshape") { showingSettings = true }
                            .labelStyle(.iconOnly)
                            .symbolEffect(.bounce, value: showingSettings)
                            .modifier(GlassButton())
                            .buttonBorderShape(.circle)
                            .controlSize(.large)
                            .accessibilityIdentifier("settings")
                            .disabled(!session.canConfigure)
                            .padding(.trailing, 20)
                    }
                    .arrives(1)
                Text(session.isRunning || session.isStarting ? session.label : "Tap Talk, then leave the app and speak.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .arrives(2)
            }
            .padding(.top, 8)

            LevelBar(level: session.isRunning ? session.level : 0)
                .frame(height: 6)
                .padding(.horizontal, 48)
                .arrives(3)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ModelPickers()
                        .disabled(!session.canConfigure)
                        .arrives(4)

                    // "Ready" makes room for the chat.
                    if let setup, session.canConfigure, !setup.isEmpty || session.conversation.isEmpty {
                        SetupCard(problems: setup) { checks += 1 }
                            .transition(.scale(scale: 0.95).combined(with: .opacity))
                    }

                    ForEach(Array(session.conversation.enumerated()), id: \.offset) { _, line in
                        Text(line.text)
                            .padding(12)
                            .background(line.isReply ? theme.glow.opacity(0.35) : theme.card, in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12))
                            .contextMenu {
                                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = line.text }
                                if !line.isReply {
                                    Button("Keep as Quick Command", systemImage: "bolt") { quick.add(line.text) }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: line.isReply ? .leading : .trailing)
                            .accessibilityLabel((line.isReply ? "OmniDive: " : "You: ") + line.text)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if !session.conversation.isEmpty, session.canConfigure {
                        Button("Clear chat", systemImage: "trash") { session.clearChat() }
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .accessibilityIdentifier("clear-chat")
                    }
                    if session.isRunning, !session.heard.isEmpty, session.heard != session.utterances.last {
                        Text(session.heard)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                    }
                }
                .padding(.horizontal, 20)
            }
            // The chat is kept: open it at its end, but start a short one at the top.
            .defaultScrollAnchor(.bottom)
            .defaultScrollAnchor(.top, for: .alignment)

            if !session.problem.isEmpty {
                Text(session.problem)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }

            if !quick.all.isEmpty {
                QuickCommandRow(commands: $quick) { command in Task { await session.start(with: command) } }
                    .disabled(!session.canConfigure)
                    .padding(.vertical, -8)
            }

            Button {
                Task {
                    if session.isRunning || session.isStarting { await session.stop() } else { await session.start() }
                }
            } label: {
                Label(buttonTitle, systemImage: session.isRunning || session.isStarting ? "stop.fill" : "waveform")
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !still)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(theme.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 20)
                    .background(LinearGradient(colors: [theme.accent, theme.blend], startPoint: .leading, endPoint: .trailing), in: Capsule())
                    .phaseAnimator(still ? [0.35] : [0.25, 0.7]) { button, glow in
                        button.shadow(color: theme.accent.opacity(glow), radius: 10 + glow * 14)
                    } animation: { _ in .easeInOut(duration: 1.4) }
            }
            .buttonStyle(PressStyle())
            .disabled(session.isStopping)
            .accessibilityIdentifier("talk-button")
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
            .arrives(5)
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: session.conversation)
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: setup)
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: session.problem)
        .animation(.spring(response: 0.45, dampingFraction: 0.8), value: quick)
        .animation(.spring(response: 0.5, dampingFraction: 0.65), value: session.eye)
        .background(Backdrop())
        .accessibilityHidden(showingSettings)
        .fullScreenCover(isPresented: .constant(session.isRunning || session.isStarting)) { VoiceScreen().environmentObject(session) }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
                .disabled(!session.canConfigure)
        }
        .onChange(of: session.canConfigure) { _, idle in
            if !idle { showingSettings = false }
        }
        .task(id: checkID) {
            guard scene == .active, session.canConfigure, !showingSettings else { return }
            let found = await session.setupProblems()
            if !Task.isCancelled { setup = found }
        }
        .onChange(of: session.actionChoice) { session.settingsDidChange() }
        .onChange(of: session.voiceChoice) { session.settingsDidChange() }
    }

    /// Checked again whenever one of these changes, such as on coming back from the runner app.
    private var checkID: String {
        "\(scene) \(session.canConfigure) \(showingSettings) \(session.actionChoice.rawValue) \(session.voiceChoice.rawValue) \(checks)"
    }

    private var buttonTitle: String {
        if session.isStarting { return "Cancel" }
        if session.isStopping { return "Stopping…" }
        return session.isRunning ? "Stop" : "Talk"
    }
}

/// Says what is missing before the user talks to an app that can't act.
private struct SetupCard: View {
    @Environment(\.theme) private var theme
    let problems: [String]
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if problems.isEmpty {
                Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                ForEach(problems, id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Check Again", systemImage: "arrow.clockwise", action: retry)
                    .frame(minHeight: 44)
            }
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(theme.card, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityIdentifier("setup")
    }
}

/// Liquid Glass needs iOS 26; earlier versions get the closest system style.
private struct GlassButton: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

struct ModelPickers: View {
    @Environment(\.theme) private var theme
    @EnvironmentObject private var session: SessionController
    @AppStorage(SpeechPipeline.Language.setting) private var language = SpeechPipeline.Language.english
    @State private var showingActions = false

    private var actionTitle: String {
        switch session.actionChoice {
        case .automatic: "Automatic"
        case .live: "ChatGPT Live"
        case .model(let id): session.actionCatalog.model(id).name
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 0) {
                Button {
                    showingActions = true
                } label: {
                    HStack {
                        Label("Actions", systemImage: "hand.tap")
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(actionTitle)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(.tint)
                        Image(systemName: "chevron.right")
                            .font(.caption.bold())
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.trailing, 8)
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("action-model")
                .sheet(isPresented: $showingActions) {
                    ActionModelPicker(catalog: session.actionCatalog)
                }
                .onChange(of: session.canConfigure) { _, idle in
                    if !idle { showingActions = false }
                }
                if session.actionChoice != .live {
                Divider()
                LabeledContent {
                    Picker("Voice input", selection: $session.voiceChoice) {
                        ForEach([VoiceChoice.automatic, .server, .soniox, .apple], id: \.self) { choice in
                            Text(choice.title).tag(choice)
                        }
                        Section("OpenRouter · Live (alpha)") {
                            options(live: true)
                        }
                        Section("OpenRouter · After a pause") {
                            options(live: false)
                        }
                    }
                    .labelsHidden()
                    .accessibilityIdentifier("voice-model")
                } label: {
                    Label("Voice input", systemImage: "waveform")
                }
                .frame(minHeight: 48)
                if usesAppleSpeech || session.voiceChoice == .server {
                    Divider()
                    LabeledContent {
                        Picker("Spoken language", selection: $language) {
                            ForEach(SpeechPipeline.Language.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("spoken-language")
                    } label: {
                        Label("Spoken language", systemImage: "globe")
                    }
                    .frame(minHeight: 48)
                }
                }
            }
            .pickerStyle(.menu)
            .buttonStyle(.borderless)
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .background(theme.card, in: RoundedRectangle(cornerRadius: 16))

            Text(hint)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.25), value: hint)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
        }
    }

    private func options(live: Bool) -> some View {
        ForEach(OpenRouterSpeechRecognizer.Model.allCases.filter { $0.isLive == live }, id: \.self) { model in
            let choice = VoiceChoice.openRouter(model)
            Text(choice.title).tag(choice)
        }
    }

    private var usesAppleSpeech: Bool {
        session.voiceChoice == .apple || (session.voiceChoice == .automatic && SecretStore.get(.soniox) == nil)
    }

    private var hint: String {
        if session.isRunning { return "Stop the session to change models." }
        if session.actionChoice == .live { return "ChatGPT hears you directly and sees your screen while a session runs. It answers as text. If it isn’t available, Claude takes over." }
        switch session.voiceChoice {
        case .automatic: return "Automatic uses Soniox when a key is available, otherwise Apple Speech."
        case .apple: return SpeechPipeline.worksOffline
            ? "Apple Speech listens on this iPhone. Your voice isn’t sent anywhere."
            : "This iPhone hasn’t downloaded this language yet, so Apple’s servers listen for now. Turn on Dictation in Settings › General › Keyboard to get it."
        case .server: return "Your own server writes down each command after you pause. A link that starts with http:// needs Tailscale on. Use the Stop button for an immediate stop."
        case .soniox: return "Live transcription with your Soniox key."
        case .openRouter(let model):
            return model.isLive
                ? "Live audio goes to OpenRouter. Requires Realtime access and bills while connected."
                : "OpenRouter transcribes each command after you pause. Use the Stop button for an immediate stop."
        }
    }
}

private struct LevelBar: View {
    @Environment(\.theme) private var theme
    let level: Float

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.12))
                Capsule()
                    .fill(LinearGradient(colors: [theme.glow, theme.accent], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(6, proxy.size.width * CGFloat(level)))
                    .animation(.linear(duration: 0.1), value: level)
            }
        }
    }
}
