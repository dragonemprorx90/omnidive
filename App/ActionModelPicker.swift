// Modified by the OmniDive project (2026) from DanielOu1208/stardive.
import ActionModels
import SwiftUI

struct ActionModelPicker: View {
    let catalog: ActionCatalog
    @EnvironmentObject private var session: SessionController
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            ThemedForm {
                if !searching {
                    liveSection
                    if session.actionChoice != .live { preferences }
                }
                if catalog.failed {
                    Button {
                        Task { await catalog.refresh() }
                    } label: {
                        Label(catalog.models.isEmpty ? "Catalog unavailable. Retry" : "Showing cached prices. Retry",
                              systemImage: "arrow.clockwise")
                            .font(.subheadline)
                    }
                }
                modelSections
            }
            .navigationTitle("Action Model")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search models or providers")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                        .accessibilityIdentifier("actions-done")
                }
            }
            .refreshable { await catalog.refresh() }
            .task { await catalog.refresh() }
            .disabled(!session.canConfigure)
        }
    }

    private var liveSection: some View {
        Section {
            Button { choose(.live) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "phone.and.waveform").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("ChatGPT Live").font(.body.weight(.medium))
                        Text("One open call: it hears you and sees the screen").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if session.actionChoice == .live { checkmark }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("live")
            NavigationLink {
                LiveAccountView()
            } label: {
                LabeledContent("ChatGPT account", value: session.liveAccount.signedIn ? "Signed in" : "Sign in")
            }
            .accessibilityIdentifier("live-account")
            if session.actionChoice == .live {
                Button("Go Back to Claude") { choose(session.standIn ?? .automatic) }
            }
        } header: {
            Text("Live")
        } footer: {
            Text("Unofficial. Needs a ChatGPT plan with Skydive. The models below hear you as text instead, know every button by name, and cost only what you use.")
        }
    }

    @ViewBuilder private var preferences: some View {
        @Bindable var catalog = catalog
        let choice = session.actionChoice
        let model = catalog.model(choice.primaryID)
        let provider = catalog.provider(for: choice)
        Section {
            if choice.claude == nil {
                if provider == nil {
                    Picker(selection: $catalog.routing) {
                        ForEach(OpenRouterRouting.allCases, id: \.self) { route in
                            Text(route.title).tag(route)
                        }
                    } label: {
                        Label("Routing", systemImage: "arrow.triangle.branch")
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("action-routing")
                }
                NavigationLink {
                    ProviderPicker(catalog: catalog, choice: choice)
                } label: {
                    LabeledContent {
                        Text(provider ?? "Automatic").lineLimit(1)
                    } label: {
                        Label("Provider", systemImage: "server.rack")
                    }
                }
                .accessibilityIdentifier("action-provider")
            }
            if let levels = model.efforts, !levels.isEmpty {
                let effort = Binding<String?>(
                    get: { catalog.effort(for: choice) },
                    set: { catalog.setEffort($0, for: choice) }
                )
                Picker(selection: effort) {
                    Text(model.defaultEffort.map { "Default (\(effortTitle($0)))" } ?? "Model default")
                        .tag(nil as String?)
                    ForEach(levels, id: \.self) { level in
                        Text(effortTitle(level)).tag(Optional(level))
                    }
                } label: {
                    Label("Reasoning", systemImage: "brain")
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("action-effort")
            }
        } header: {
            Text(choice == .automatic ? "Automatic · \(model.name)" : model.name)
        } footer: {
            if choice.claude != nil {
                Text("Uses your Claude API key and credit.")
            } else if provider != nil {
                Text("This provider overrides routing. Choose “Use routing preference” to reset it.")
            } else if catalog.routing == .ultrafast {
                Text("Ultra Fast may cost more. Falls back to priority, then standard endpoints.")
            } else if catalog.routing == .recommended {
                Text(recommendation(for: model.id))
            }
        }

        Section {
            Button { choose(.automatic) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles").foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Automatic").font(.body.weight(.medium))
                        Text("DeepSeek first, then GPT if needed")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if session.actionChoice == .automatic { checkmark }
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("automatic")
        } footer: {
            Text("OpenRouter base prices per 1M tokens. Images and provider rates can change the total.")
        }
    }

    private func recommendation(for id: String) -> String {
        switch ActionPreset(rawValue: id) {
        case .deepSeek: "Tries Modal Fast, Fireworks Ultrafast, then Particle Fast. These tiers can cost more."
        case .terra: "Tries OpenAI Fast before standard. Priority pricing may apply."
        default: "Prefers the lowest response latency."
        }
    }

    private func effortTitle(_ effort: String) -> String {
        switch effort {
        case "none": "Off"
        case "xhigh": "Extra high"
        default: effort.capitalized
        }
    }

    @ViewBuilder private var modelSections: some View {
        let favorites = catalog.favorites.map(catalog.model)
        let recommended = ActionPreset.allCases.map { catalog.model($0.rawValue) }
            .filter { !catalog.favorites.contains($0.id) }
        let claude = CatalogModel.claude.filter { !catalog.favorites.contains($0.id) }
        let other = catalog.models.filter {
            ActionPreset(rawValue: $0.id) == nil && !catalog.favorites.contains($0.id)
        }
        if searching {
            let results = (favorites + claude + recommended + other).filter { $0.matches(query) }
            if results.isEmpty && !catalog.loading {
                ContentUnavailableView.search(text: query).listRowBackground(Color.clear)
            } else {
                section("Results · USD per 1M tokens", models: results)
            }
        } else {
            section("Favorites", models: favorites)
            section("Claude · Your API key", models: claude)
            section("Recommended", models: recommended)
            section("All Models", models: other)
        }
        if catalog.loading {
            HStack {
                ProgressView()
                Text("Updating OpenRouter models…").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func section(_ title: String, models: [CatalogModel]) -> some View {
        if !models.isEmpty {
            Section {
                ForEach(models) { model in
                    row(model)
                }
            } header: {
                HStack {
                    Text(title)
                    Spacer()
                    Text("\(models.count)").monospacedDigit()
                }
            }
        }
    }

    private func row(_ model: CatalogModel) -> some View {
        let pinned = catalog.favorites.contains(model.id)
        let selected = session.actionChoice == .model(model.id)
        return HStack(spacing: 0) {
            Button { choose(.model(model.id)) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.name).font(.body.weight(.medium))
                        Text("\(model.provider)  ·  \(model.inputPrice) in  /  \(model.outputPrice) out")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selected { checkmark }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("model-\(model.id)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button {
                withAnimation { catalog.toggleFavorite(model.id) }
            } label: {
                Image(systemName: pinned ? "star.fill" : "star")
                    .foregroundStyle(pinned ? Color.yellow : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("\(pinned ? "Unpin" : "Pin") \(model.name)")
            .accessibilityIdentifier("pin-\(model.id)")
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 9, leading: 18, bottom: 9, trailing: 5))
    }

    private var checkmark: some View {
        Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
    }

    private func choose(_ choice: ActionChoice) {
        guard session.canConfigure else { return }
        session.actionChoice = choice
        dismiss()
    }
}
