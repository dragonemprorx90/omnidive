import AgentLoop
import Foundation
import StardiveProtocol

/// What a live session needs of the phone beyond `PhoneControl`.
public protocol LivePhone: PhoneControl {
    /// A JPEG of the screen, two pixels a point.
    func picture() async throws -> Data
    /// One finger along the points, in screen points, the same time for each stretch. A repeated point is a rest.
    func trace(_ points: [(x: Double, y: Double)], seconds: Double) async throws
}

enum LiveAim {
    /// A near miss of a small control is moved onto it. The live model only sees a picture, and the
    /// phone knows where its controls are. A point on any control stays where it is.
    static func corrected(x: Double, y: Double, on screen: Observation) -> (x: Double, y: Double) {
        func distance(_ control: ScreenElement) -> Double {
            hypot(max(control.x - x, 0, x - control.x - control.width), max(control.y - y, 0, y - control.y - control.height))
        }
        let controls = screen.elements.filter { !["StaticText", "Image", "ProgressIndicator", "ActivityIndicator", "PageIndicator"].contains($0.kind) }
        guard !controls.contains(where: { distance($0) == 0 }) else { return (x, y) }
        let near = controls.filter { distance($0) <= 12 && $0.width <= 140 && $0.height <= 70 }.sorted { distance($0) < distance($1) }
        // Between two equally near ones, there is no telling which was meant.
        guard let nearest = near.first, near.count == 1 || distance(near[1]) - distance(nearest) >= 4 else { return (x, y) }
        return (nearest.centerX, nearest.centerY)
    }

    /// The runner takes 2 to 64 points, each stretch as long as the others.
    static func path(_ spots: [Spot], rest: Double, on screen: Observation) -> (points: [(x: Double, y: Double)], seconds: Double) {
        let step = 0.05
        let corners = spots.map { (x: $0.x * screen.width, y: $0.y * screen.height) }
        var points = Array(repeating: corners[0], count: 1 + min(30, Int(rest / step)))
        let stretches = max(1, corners.count - 1), each = max(1, min(8, 30 / stretches))
        for (from, to) in zip(corners, corners.dropFirst()) {
            for part in 1...each {
                let share = Double(part) / Double(each)
                points.append((from.x + (to.x - from.x) * share, from.y + (to.y - from.y) * share))
            }
        }
        if points.count > 60 {
            let all = points
            points = (0..<60).map { all[$0 * (all.count - 1) / 59] }
        }
        // Resting at the end keeps a list from sliding on, and drops an icon where it is.
        points += [corners.last!, corners.last!]
        return (points, Double(points.count - 1) * step)
    }
}
