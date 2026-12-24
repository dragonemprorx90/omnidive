import SafariServices
import SwiftUI

/// Signs in to ChatGPT for Live, or out again.
struct LiveAccountView: View {
    @EnvironmentObject private var session: SessionController
    @State private var login: Task<Void, Never>?
    @State private var problem = ""
    @State private var page: Page?

    private var account: LiveAccount { session.liveAccount }

    private struct Page: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private struct Browser: UIViewControllerRepresentable {
        let url: URL
        func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
        func updateUIViewController(_: SFSafariViewController, context: Context) {}
    }

    var body: some View {
        ThemedForm {
            Section {
                if account.signedIn {
                    Label("Signed in", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Sign Out", role: .destructive) {
                        do { try account.logout() } catch { problem = error.localizedDescription }
                        if session.actionChoice == .live { session.actionChoice = session.standIn ?? .automatic }
                    }
                } else if account.busy {
                    if !account.code.isEmpty {
                        Text(account.code).font(.title2.monospaced().bold()).privacySensitive().textSelection(.enabled)
                        Button("Copy Code and Open ChatGPT", systemImage: "doc.on.doc") {
                            UIPasteboard.general.setItems([["public.utf8-plain-text": account.code]], options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(120)])
                            page = Page(url: URL(string: "https://auth.openai.com/codex/device")!)
                        }
                    } else {
                        HStack { Text("Waiting for ChatGPT…"); Spacer(); ProgressView() }
                    }
                    Button("Cancel", role: .cancel) { login?.cancel() }
                } else {
                    Button("Sign In with ChatGPT", systemImage: "person.crop.circle") { signIn { try await account.browserLogin() } }
                        .accessibilityIdentifier("live-sign-in")
                    Button("Use a Code Instead") { signIn { try await account.login() } }
                }
                if !problem.isEmpty { Text(problem).foregroundStyle(.orange).font(.subheadline) }
            } footer: {
                Text("You sign in on OpenAI’s own page, which may call it Codex. OmniDive never sees your password. The sign-in stays in this iPhone’s Keychain.")
            }
            Section("Before you use Live") {
                Label("It needs a ChatGPT plan with Skydive and uses that plan’s allowance.", systemImage: "creditcard")
                Label("While a session runs, your microphone and everything on your screen, notifications too, go to OpenAI.", systemImage: "eye")
                Label("OpenAI doesn’t offer this to other apps. It can stop working any day, and OpenAI could limit an account that uses it.", systemImage: "exclamationmark.triangle")
                Label("If Live isn’t available, Claude takes over when its key is saved.", systemImage: "arrow.triangle.2.circlepath")
            }
            .font(.subheadline)
        }
        .navigationTitle("ChatGPT Live")
        .onChange(of: account.browserURL) { _, url in page = url.map { Page(url: $0) } }
        .onChange(of: account.busy) { _, busy in if !busy { page = nil } }
        .onDisappear { if !account.signedIn { login?.cancel() } }
        .sheet(item: $page, onDismiss: { if account.browserURL != nil { login?.cancel() } }) { Browser(url: $0.url).ignoresSafeArea() }
    }

    private func signIn(_ way: @escaping () async throws -> Void) {
        problem = ""
        login = Task {
            do {
                try await way()
                session.settingsDidChange()
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}
