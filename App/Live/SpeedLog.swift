import Foundation
import SwiftUI

/// Where the time of one request or live session went. Only times, never what was said or shown.
struct SpeedRun: Codable, Equatable, Identifiable {
    var id = UUID()
    var date = Date()
    var engine: String
    var steps = 0
    /// Seconds, all steps together.
    var thinking = 0.0
    var looking = 0.0
    var touching = 0.0
    /// Seconds from the end of the sentence to the end of the task.
    var waited: Double?
    /// Each request to the phone with its seconds, such as "look 1.9".
    var calls: [String]?

    var perStep: Double { steps > 0 ? (thinking + looking + touching) / Double(steps) : 0 }

    mutating func add(thinking: Double, looking: Double, touching: Double, steps: Int = 1) {
        self.thinking += thinking
        self.looking += looking
        self.touching += touching
        self.steps += steps
    }
}

/// The last runs of both engines, so that they can be compared on the phone they run on.
struct SpeedLog {
    static let kept = 30
    private let defaults: UserDefaults
    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    var runs: [SpeedRun] {
        defaults.data(forKey: "speedRuns").flatMap { try? JSONDecoder().decode([SpeedRun].self, from: $0) } ?? []
    }

    /// Adds a run, or replaces it while its session goes on. Newest first.
    func keep(_ run: SpeedRun) {
        guard run.steps > 0 else { return }
        let all = [run] + runs.filter { $0.id != run.id }
        defaults.set(try? JSONEncoder().encode(Array(all.prefix(Self.kept))), forKey: "speedRuns")
    }

    func clear() { defaults.removeObject(forKey: "speedRuns") }

    /// Seconds a step per engine, over all its kept steps.
    static func averages(_ runs: [SpeedRun]) -> [SpeedRun] {
        Dictionary(grouping: runs, by: \.engine).map { engine, runs in
            runs.reduce(into: SpeedRun(engine: engine)) { $0.add(thinking: $1.thinking, looking: $1.looking, touching: $1.touching, steps: $1.steps) }
        }.sorted { ($0.perStep, $0.engine) < ($1.perStep, $1.engine) }
    }
}

struct SpeedView: View {
    @State private var runs: [SpeedRun] = []

    var body: some View {
        ThemedForm {
            if runs.isEmpty {
                Text("Nothing measured yet. Ask Musa to do something first.").foregroundStyle(.secondary)
            } else {
                Section {
                    ForEach(SpeedLog.averages(runs)) { SpeedRow(run: $0, title: $0.engine) }
                } header: {
                    Text("Seconds a step")
                } footer: {
                    Text("AI is thinking time, Screen is waiting for and reading the screen, Runner is the touch itself. A step is one tap, text or swipe. Waited is counted from when you stop talking; some of the rest happens while you still talk.")
                }
                Section("Latest") {
                    ForEach(runs) { SpeedRow(run: $0, title: "\($0.engine) · \($0.date.formatted(date: .omitted, time: .shortened))") }
                }
                Button("Copy All", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = runs.map { run in
                        String(format: "%@ %@: %d steps, %.2f s each (AI %.2f, screen %.2f, runner %.2f)", run.date.formatted(), run.engine,
                               run.steps, run.perStep, run.thinking / Double(run.steps), run.looking / Double(run.steps), run.touching / Double(run.steps))
                            + (run.waited.map { String(format: ", waited %.1f s", $0) } ?? "") + (run.calls.map { " [" + $0.joined(separator: ", ") + "]" } ?? "")
                    }.joined(separator: "\n")
                }
                Button("Clear", role: .destructive) {
                    SpeedLog().clear()
                    runs = []
                }
            }
        }
        .navigationTitle("Speed")
        .onAppear { runs = SpeedLog().runs }
    }
}

private struct SpeedRow: View {
    @Environment(\.theme) private var theme
    let run: SpeedRun
    let title: String

    private var parts: [(name: String, seconds: Double, color: Color)] {
        let steps = Double(max(1, run.steps))
        return [("AI", run.thinking / steps, theme.accent), ("Screen", run.looking / steps, theme.glow), ("Runner", run.touching / steps, .white.opacity(0.7))]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.1f s", run.perStep)).monospacedDigit().bold()
            }
            GeometryReader { proxy in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.name) { part in
                        Capsule().fill(part.color).frame(width: max(2, (proxy.size.width - 4) * part.seconds / max(run.perStep, 0.01)))
                    }
                }
            }
            .frame(height: 6)
            HStack(spacing: 12) {
                ForEach(parts, id: \.name) { part in
                    HStack(spacing: 4) {
                        Circle().fill(part.color).frame(width: 7, height: 7)
                        Text(String(format: "%@ %.1f", part.name, part.seconds)).monospacedDigit().lineLimit(1)
                    }
                }
                Spacer()
                if let waited = run.waited { Text(String(format: "waited %.1f s", waited)).monospacedDigit() }
                Text(run.steps == 1 ? "1 step" : "\(run.steps) steps")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
