// Modified by the OmniDive project (2026) from DanielOu1208/stardive.
import ActionModels
import AVFoundation
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var session: SessionController
    @State private var showingCountdownWarning = false
    @AppStorage("animations") private var animations = true

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    NavigationLink {
                        EyePicker(eye: $session.eye)
                    } label: {
                        HStack(spacing: 14) {
                            LiveEye(eye: session.eye, share: 0.38)
                                .frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 14))
                            VStack(alignment: .leading) {
                                Text(session.eye.title)
                                Text(session.eye.group.rawValue)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityIdentifier("eye")
                    Toggle("Animations", isOn: $animations)
                        .accessibilityIdentifier("animations")
                } header: {
                    Text("Eye")
                } footer: {
                    Text("The eye also sets the app’s colours, voice screen and icon. Animations pause in Low Power Mode; the eye still moves while you talk.")
                }

                Section {
                    ForEach(KeyProvider.allCases, id: \.self) { provider in
                        ProviderRow(provider: provider)
                    }
                    NavigationLink {
                        LiveAccountView()
                    } label: {
                        LabeledContent {
                            Text(session.liveAccount.signedIn ? "Signed in" : "Sign in").foregroundStyle(.tint)
                        } label: {
                            Label("ChatGPT Live", systemImage: "phone.and.waveform")
                        }
                    }
                    .accessibilityIdentifier("settings-live")
                } header: {
                    Text("Keys and Accounts")
                } footer: {
                    Label("Keys are stored in this iPhone’s Keychain.", systemImage: "lock.fill")
                }

                if session.actionChoice.claude != nil || Spending().total(.month) > 0 {
                    Section {
                        LabeledContent("Today", value: Spending.text(Spending().total(.day)))
                        LabeledContent("This month", value: Spending.text(Spending().total(.month)))
                    } header: {
                        Text("Claude Cost")
                    } footer: {
                        Text("Counted by OmniDive at list prices. Requests you interrupt aren’t included; the Claude Console has the exact bill.")
                    }
                }

                Section("Models") {
                    ModelPickers()
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }

                Section {
                    Toggle("Speak replies", isOn: $session.speaksReplies)
                        .disabled(!session.canConfigure)
                        .accessibilityIdentifier("speak-replies")
                    if session.speaksReplies, SecretStore.get(.voiceServer) != nil {
                        Toggle("Use my server’s voice", isOn: $session.speaksWithServer)
                            .disabled(!session.canConfigure)
                            .accessibilityIdentifier("server-voice")
                    }
                    if session.speaksReplies, !session.speaksWithServer || SecretStore.get(.voiceServer) == nil {
                        SystemVoicePicker()
                            .disabled(!session.canConfigure)
                    }
                } header: {
                    Text("Voice Replies")
                } footer: {
                    Text("Answers always show as text at the top of the screen. Turn this on to hear them too. The iPhone’s own voice starts sooner than your server’s.")
                }

                Section {
                    Toggle("Only when I say “Musa”", isOn: $session.onlyWhenCalled)
                        .disabled(!session.canConfigure)
                        .accessibilityIdentifier("only-when-called")
                } header: {
                    Text("Listening")
                } footer: {
                    Text("Ignores everything that doesn’t start with its name, as in “Musa, open YouTube”. In a session you can also say “ignore my voice while you play” or “Musa, listen to me”. Stopping by voice then needs the name too: “Musa, stop”.")
                }

                Section {
                    Picker("Pause after", selection: $session.ongoingMinutes) {
                        ForEach([10, 30, 60, 120], id: \.self) { Text("\($0) minutes") }
                    }
                    .accessibilityIdentifier("ongoing-minutes")
                    Picker("Or when Claude cost", selection: $session.ongoingDollars) {
                        ForEach([0.5, 1, 2, 5], id: \.self) { Text(Spending.text($0)) }
                    }
                    .accessibilityIdentifier("ongoing-dollars")
                } header: {
                    Text("Long Tasks")
                } footer: {
                    Text("For tasks that go on, such as “play this chess game against the computer”. While it waits, it only asks Claude about once a minute. Only Claude models are counted in dollars.")
                }
                .disabled(!session.canConfigure)

                Section {
                    Toggle("Learn about me", isOn: $session.learnsAboutMe)
                        .disabled(!session.canConfigure)
                        .accessibilityIdentifier("learn-about-me")
                    NavigationLink("What OmniDive knows") { MemoryView(memory: session.memory) }
                        .accessibilityIdentifier("memory")
                } header: {
                    Text("Memory")
                } footer: {
                    Text("OmniDive keeps what you tell it about yourself, such as names and favourite apps. It stays on this iPhone and goes to your AI model with each request. Say “remember…”, “forget…” or “what do you know about me?”. To teach it something, say how it’s done, or say “Let me show you how to…” and do it yourself.")
                }

                Section {
                    Toggle("Skip action countdowns", isOn: Binding(
                        get: { session.skipActionCountdowns },
                        set: { skip in
                            if skip { showingCountdownWarning = true }
                            else { session.skipActionCountdowns = false }
                        }
                    ))
                    .accessibilityIdentifier("skip-action-countdowns")
                    .alert("Skip action countdowns?", isPresented: $showingCountdownWarning) {
                        Button("Cancel", role: .cancel) {}
                        Button("Skip Countdowns", role: .destructive) {
                            session.skipActionCountdowns = true
                        }
                    } message: {
                        Text("OmniDive can send messages, post, make payments, or delete items immediately, even if it misunderstands you. You won’t have time to cancel. This stays on until you turn it off.")
                    }
                } header: {
                    Text("Safety")
                } footer: {
                    Text(session.skipActionCountdowns
                         ? "Actions run without a countdown. Turn this off to restore the time to cancel."
                         : "By default, OmniDive gives you three seconds to cancel actions it identifies as risky.")
                }

                Section("Diagnostics") {
                    NavigationLink("Speed") { SpeedView() }
                        .accessibilityIdentifier("speed")
                    NavigationLink("Recent problems") { ProblemsView() }
                        .accessibilityIdentifier("recent-problems")
                    NavigationLink("Recent taps") { RecentTapsView() }
                        .accessibilityIdentifier("recent-taps")
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                        .accessibilityIdentifier("settings-done")
                }
            }
        }
    }
}

private struct RecentTapsView: View {
    @EnvironmentObject private var session: SessionController
    @State private var taps: [String] = []

    var body: some View {
        ThemedForm {
            if taps.isEmpty {
                Text("No recent taps").foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(taps.indices, id: \.self) { index in
                        Text(taps[index]).monospacedDigit()
                    }
                } footer: {
                    Text("Newest first. Each attempted tap shows the target, screen coordinates and age of the screen used to choose it. Up to 20 entries stay in memory until the app quits.")
                }
                Button("Clear tap history", role: .destructive) {
                    session.clearTaps()
                    taps = []
                }
            }
        }
        .navigationTitle("Recent taps")
        .onAppear { taps = session.recentTaps }
    }
}

private extension KeyProvider {
    var icon: String {
        switch self {
        case .claude: "sparkle"
        case .openRouter: "arrow.triangle.branch"
        case .soniox: "waveform"
        case .voiceServer: "server.rack"
        }
    }

    var tint: Color {
        switch self {
        case .claude: .crimson
        case .openRouter: .violet
        case .soniox: .magenta
        case .voiceServer: .indigo
        }
    }

    var summary: String {
        switch self {
        case .claude: "Actions, billed to your Claude API credit"
        case .openRouter: "Actions and voice input"
        case .soniox: "Optional live transcription"
        case .voiceServer: "Voice input and spoken replies"
        }
    }

    var explanation: String {
        switch self {
        case .claude: "Claude powers actions with your own API credit. Voice input can use Apple Speech for free."
        case .openRouter: "OpenRouter powers actions and can also transcribe your voice."
        case .soniox: "Soniox transcribes as you speak. Without a key, Automatic uses Apple Speech."
        case .voiceServer: "Paste the server’s link, like https://key@server:8443. Your voice goes only to that server."
        }
    }
}

private struct ProviderRow: View {
    let provider: KeyProvider
    @State private var saved = false

    var body: some View {
        NavigationLink {
            KeyEditor(provider: provider, saved: $saved)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: provider.icon)
                    .symbolEffect(.bounce, value: saved)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(provider.tint, in: .rect(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text(provider.rawValue)
                    Text(provider.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if saved {
                    Label("Saved", systemImage: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.green)
                } else {
                    Text("Add").foregroundStyle(.tint)
                }
            }
            .padding(.vertical, 5)
        }
        .accessibilityIdentifier("provider-\(provider.account.rawValue)")
        .onAppear { saved = SecretStore.get(provider.account) != nil }
    }
}

private struct KeyEditor: View {
    let provider: KeyProvider
    @Binding var saved: Bool
    @EnvironmentObject private var session: SessionController
    @State private var draft = ""
    @State private var replacing = false
    @State private var confirmingRemoval = false
    @State private var testing = false
    @State private var result: KeyProvider.Check?
    @State private var tested = ""
    @State private var storageError: String?

    private var editing: Bool { !saved || replacing }
    private var input: String? { KeyProvider.cleaned(draft).flatMap { provider.accepts($0) ? $0 : nil } }

    var body: some View {
        ThemedForm {
            Section {
                if editing {
                    HStack {
                        Image(systemName: "key.fill").foregroundStyle(.secondary)
                        SecureField(replacing ? "New API key" : "Paste API key", text: $draft)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .privacySensitive()
                            .accessibilityIdentifier("key-input")
                            .onChange(of: draft) { resetFeedback() }
                    }
                    if !draft.isEmpty && input == nil {
                        Text(provider == .voiceServer ? "Enter the whole link, starting with https:// or http://" : "Enter a single key without spaces.").foregroundStyle(.red)
                    }
                    Button(replacing ? "Save Replacement" : "Save Key", action: save)
                        .disabled(input == nil || result == .rejected)
                        .accessibilityIdentifier("save-key")
                    if replacing {
                        Button("Cancel Replacement", role: .cancel) { finishEditing() }
                    }
                } else {
                    Label("Saved in Keychain", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Button("Replace Key") {
                        resetFeedback()
                        replacing = true
                    }
                }
            } header: {
                Text("API Key")
            } footer: {
                if replacing {
                    Text("The saved key stays in use until you save its replacement.")
                } else {
                    Text(provider.explanation)
                }
            }

            Section {
                Button {
                    resetFeedback()
                    testing = true
                } label: {
                    HStack {
                        Label(editing && saved ? "Test New Key" : "Test Connection", systemImage: "network")
                        Spacer()
                        if testing { ProgressView() }
                    }
                }
                .disabled(editing && input == nil)
                .accessibilityIdentifier("test-key")
                if let result {
                    Label(provider.message(for: result, key: tested), systemImage: result == .accepted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(result == .accepted ? Color.green : Color.orange)
                        .font(.subheadline)
                }
            } footer: {
                Text("Checks the key with \(provider.rawValue) without sending audio or screenshots.")
            }

            Section {
                if let dashboard = provider.dashboard {
                    Link(destination: dashboard) {
                        Label("Get API key from \(provider.rawValue)", systemImage: "arrow.up.right.square")
                    }
                }
                if !editing {
                    Button("Remove Key", role: .destructive) { confirmingRemoval = true }
                        .accessibilityIdentifier("remove-key")
                }
            }
        }
        .disabled(testing)
        .navigationTitle(provider.rawValue)
        .task(id: testing) {
            guard testing else { return }
            guard let key = editing ? input : SecretStore.get(provider.account) else {
                storageError = "Couldn’t read the key. Reopen Settings and try again."
                testing = false
                return
            }
            tested = key
            let check = await provider.check(key: key)
            guard !Task.isCancelled else { return }
            result = check
            testing = false
        }
        .alert("Remove \(provider.rawValue) key?", isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive) {
                guard session.canConfigure else { return }
                guard SecretStore.remove(provider.account) else {
                    storageError = "Couldn’t remove the key. Try again."
                    return
                }
                saved = false
                finishEditing()
                session.settingsDidChange()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes the key from this iPhone. It won’t revoke it at \(provider.rawValue).")
        }
        .alert("Keychain", isPresented: Binding(get: { storageError != nil }, set: { if !$0 { storageError = nil } })) {
            Button("OK") {}
        } message: {
            Text(storageError ?? "")
        }
    }

    private func save() {
        guard session.canConfigure, let input else { return }
        guard SecretStore.set(input, for: provider.account) else {
            storageError = "Couldn’t save the key. Try again."
            return
        }
        saved = true
        finishEditing()
        testing = true  // Saving shows at once whether the saved key works.
        // Automatic only knows OpenRouter's models, so a Claude key on its own needs a Claude model chosen.
        if provider == .claude, session.actionChoice == .automatic, SecretStore.get(.openrouter) == nil {
            session.actionChoice = .model(ClaudeModel.haiku.catalogID)
        }
        if provider == .voiceServer, session.voiceChoice == .automatic { session.voiceChoice = .server }
        session.settingsDidChange()
    }

    private func finishEditing() {
        draft = ""
        replacing = false
        resetFeedback()
    }

    private func resetFeedback() {
        result = nil
        storageError = nil
    }
}

/// Picks who speaks the replies, and lets them say a sentence.
private struct SystemVoicePicker: View {
    @AppStorage(SystemVoice.setting) private var chosen = ""
    @State private var voices: [AVSpeechSynthesisVoice] = []
    @State private var synthesizer = AVSpeechSynthesizer()

    var body: some View {
        Picker("Voice", selection: $chosen) {
            Text("Standard").tag("")
            ForEach(voices, id: \.identifier) { Text(SystemVoice.title($0)).tag($0.identifier) }
        }
        .pickerStyle(.navigationLink)
        .accessibilityIdentifier("system-voice")
        .onAppear { voices = SystemVoice.voices() }
        .onChange(of: chosen) {
            synthesizer.stopSpeaking(at: .immediate)
            synthesizer.speak(SystemVoice.utterance("Hi, I’m Musa. This is how I sound."))
        }
    }
}
