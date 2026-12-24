import SwiftUI
import UIKit

/// The eyes to choose from: on the voice screen, in the app and on the Home Screen.
/// The drawings are in EyeDrawings.swift.
struct EyeStyle: Identifiable, Equatable {
    enum Group: String, CaseIterable {
        case omni = "Cursor Eyes", sharingan = "Sharingan", mangekyo = "Mangekyō Sharingan", eternal = "Eternal Mangekyō"
        case rinnegan = "Rinnegan", clan = "Byakugan & Other Eyes", sage = "Sage Mode", beast = "Tailed Beasts"
    }

    let id: String
    let title: String
    let group: Group
    /// The light around the eye while it listens, and the rings spreading from it.
    var tint = UIColor(Color.crimson)
    var ripples = UIColor(Color.violet)
    /// Which way it turns: 1 is clockwise, 0 keeps slits and bars upright.
    var spin: Double = -1
    /// Size of the cursor in the pupil, as a share of the radius.
    var cursor: CGFloat = 0.34
    let paint: (EyeBrush) -> Void

    var theme: Theme {
        func shade(_ color: UIColor) -> Theme.Shade {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            color.getRed(&red, green: &green, blue: &blue, alpha: nil)
            return .init(red: red, green: green, blue: blue)
        }
        return Theme(main: shade(tint).readable, second: shade(ripples))
    }

    static func == (one: EyeStyle, other: EyeStyle) -> Bool { one.id == other.id }

    /// The one OmniDive starts with, which is also its icon.
    static let first = "blades"

    static func named(_ id: String?) -> EyeStyle { all.first { $0.id == id } ?? all.first { $0.id == first } ?? all[0] }

    /// Nil is the app's main icon. The names are listed in project.yml.
    var iconName: String? { id == Self.first ? nil : "Eye-\(id)" }
    var image: UIImage { UIImage(named: "\(iconName ?? "AppIcon")60x60") ?? UIImage() }
}

/// Paints on an iris with its center at 0, 0 and a radius of 100.
/// Shapes are written as SVG paths with absolute M, L, Q, C and Z.
struct EyeBrush {
    let context: CGContext
    let tint: UIColor
    /// Runs faster while you talk. 0 is the still picture of the icon.
    var time: Double = 0
    /// Which way the whole eye turns, as in EyeStyle.
    var spin: Double = 0
    /// Loudness of the microphone, 0 to 1.
    var level: CGFloat = 0

    /// Swings between -1 and 1; 0 in the still picture.
    func wave(_ speed: Double, _ offset: Double = 0) -> CGFloat {
        time == 0 ? 0 : CGFloat(sin(time * speed + offset))
    }

    /// How wide a pupil is: it breathes, and opens with the voice.
    var open: CGFloat { 1 + wave(1.1) * 0.16 + level * 0.9 }

    func turned(_ speed: Double, _ marks: () -> Void) {
        placed(CGAffineTransform(rotationAngle: time * speed), marks)
    }

    func scaled(_ x: CGFloat, _ y: CGFloat, _ marks: () -> Void) {
        placed(CGAffineTransform(scaleX: x, y: y), marks)
    }

    func moved(_ x: CGFloat, _ marks: () -> Void) {
        placed(CGAffineTransform(translationX: x, y: 0), marks)
    }

    private func placed(_ transform: CGAffineTransform, _ marks: () -> Void) {
        context.saveGState()
        context.concatenate(transform)
        marks()
        context.restoreGState()
    }

    /// Rings `gap` apart that drift outward from `inner` to the rim.
    func waves(_ gap: CGFloat, from inner: CGFloat = 0, _ width: CGFloat, _ color: UIColor, speed: Double = 0.35) {
        var radius = inner + gap * CGFloat((time * speed).truncatingRemainder(dividingBy: 1))
        while radius < 102 {
            if radius > max(inner, 4) { ring(radius, width, color) }
            radius += gap
        }
    }

    /// Chakra burning up from the lower rim, upright however the eye has turned.
    func flames(_ color: UIColor, strength: CGFloat = 0.42) {
        guard time != 0 else { return }
        turned(-spin) { tongues(color.withAlphaComponent(strength)) }
    }

    private func tongues(_ color: UIColor) {
        for tongue in 0..<11 {
            let x = CGFloat(tongue - 5) * 19, foot = (10_400 - min(x * x, 10_000)).squareRoot()
            let height = 46 + 24 * wave(3.1, Double(tongue) * 2.3) + level * 45
            let tip = x + 9 * wave(2.3, Double(tongue) * 1.7)
            fill("M\(x - 15) \(foot) Q\(x - 13) \(foot - height * 0.5) \(tip) \(foot - height) Q\(x + 13) \(foot - height * 0.5) \(x + 15) \(foot) Z", color)
        }
    }

    /// Fading copies of the marks behind them, further apart the louder you talk.
    func trail(_ marks: (UIColor) -> Void) {
        if time != 0 {
            for copy in [3, 2, 1] as [CGFloat] {
                placed(CGAffineTransform(rotationAngle: -spin * copy * (0.09 + level * 0.14))) {
                    marks(UIColor(red: 0.04, green: 0, blue: 0.03, alpha: 0.42 - copy * 0.1))
                }
            }
        }
        marks(UIColor(red: 0.04, green: 0, blue: 0.03, alpha: 1))
    }

    /// Bolts from the pupil to the rim, a new set several times a second.
    func lightning(_ color: UIColor) {
        guard time != 0 else { return }
        let flash = (time * 4).rounded(.down), left = 1 - (time * 4 - flash)
        for bolt in 0..<4 {
            var angle = flash * 2.4 + Double(bolt) * 1.7, path = "M\(18 * sin(angle)) \(-18 * cos(angle))"
            for step in 1...6 {
                angle += sin(flash * 12.9 + Double(bolt * 7 + step) * 78.2) * 0.32
                let reach = 18 + Double(step) * 14
                path += " L\(reach * sin(angle)) \(-reach * cos(angle))"
            }
            line(path, 6, color.withAlphaComponent(0.3 * left))
            line(path, 2.2, UIColor.white.withAlphaComponent(0.9 * left))
        }
    }

    /// Space twisting into the pupil.
    func vortex(_ color: UIColor) {
        guard time != 0 else { return }
        turned(-1.4) {
            let twist = 2.2 + Double(level) * 2
            let points = stride(from: 0.0, through: 1, by: 0.08).map { way -> String in
                let angle = way * twist, reach = 100 - 82 * way
                return "\(reach * sin(angle)) \(-reach * cos(angle))"
            }
            line("M" + points.joined(separator: " L"), 3, color, count: 7)
        }
    }

    /// Natural energy drawn into the pupil.
    func motes(_ color: UIColor) {
        guard time != 0 else { return }
        for mote in 0..<16 {
            let way = (time * 0.22 + Double(mote) * 0.618).truncatingRemainder(dividingBy: 1)
            let angle = Double(mote) * 1.18 + way * 2.5, reach = 96 - 70 * way
            disc(4.5 - 2.5 * way, color.withAlphaComponent(sin(way * .pi)), x: reach * sin(angle), y: -reach * cos(angle))
        }
    }

    func disc(_ radius: CGFloat, _ color: UIColor, x: CGFloat = 0, y: CGFloat = 0) {
        color.setFill()
        context.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
    }

    func ring(_ radius: CGFloat, _ width: CGFloat, _ color: UIColor) {
        color.setStroke()
        context.setLineWidth(width)
        context.strokeEllipse(in: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2))
    }

    /// Colors from the center out to `radius`, evenly spaced unless `stops` are given.
    func shade(_ colors: [UIColor], radius: CGFloat = 100, stops: [CGFloat]? = nil) {
        guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors.map(\.cgColor) as CFArray, locations: stops) else { return }
        context.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: radius, options: [])
    }

    /// Fills `count` copies of a shape around the center, the first turned by `from` degrees.
    func fill(_ shape: String, _ color: UIColor, count: Int = 1, from: CGFloat = 0) {
        color.setFill()
        for copy in 0..<count {
            context.addPath(Self.path(shape, turned: from + 360 * CGFloat(copy) / CGFloat(count)))
            context.fillPath()
        }
    }

    func line(_ shape: String, _ width: CGFloat, _ color: UIColor, count: Int = 1, from: CGFloat = 0) {
        color.setStroke()
        context.setLineWidth(width)
        for copy in 0..<count {
            context.addPath(Self.path(shape, turned: from + 360 * CGFloat(copy) / CGFloat(count)))
            context.strokePath()
        }
    }

    /// One closed outline made of `count` turns of `side`, which ends where its next turn starts.
    func fold(_ count: Int, start: String, side: String, _ color: UIColor) {
        let outline = CGMutablePath()
        Self.add(start, to: outline, turned: 0)
        for copy in 0..<count { Self.add(side, to: outline, turned: 360 * CGFloat(copy) / CGFloat(count)) }
        outline.closeSubpath()
        color.setFill()
        context.addPath(outline)
        context.fillPath()
    }

    /// Comma marks on a ring: a round head and a thin tail that points clockwise.
    /// The Rinne Sharingan's tails stand up straighter.
    func tomoe(_ count: Int, at distance: CGFloat, size: CGFloat, _ color: UIColor, from: CGFloat = 0, upright: Bool = false) {
        let tail = upright
            ? "M-100 0 C-95 -80 -40 -176 126 -188 C78 -165 34 -138 14 -95 L0 0 Z"
            : "M-100 0 C-102 -75 -55 -154 40 -154 C105 -154 158 -125 190 -78 C135 -112 78 -114 55 -82 L0 0 Z"
        for copy in 0..<count {
            context.saveGState()
            context.rotate(by: (from + 360 * CGFloat(copy) / CGFloat(count)) * .pi / 180)
            context.translateBy(x: 0, y: -distance)
            context.scaleBy(x: size / 100, y: size / 100)
            disc(100, color)
            fill(tail, color)
            context.restoreGState()
        }
    }

    private static func path(_ shape: String, turned degrees: CGFloat) -> CGPath {
        let path = CGMutablePath()
        add(shape, to: path, turned: degrees)
        return path
    }

    private static func add(_ shape: String, to path: CGMutablePath, turned degrees: CGFloat) {
        let turn = CGAffineTransform(rotationAngle: degrees * .pi / 180)
        for part in shape.replacing(#/[MLQCZ]/#, with: { "|\($0.output)" }).split(separator: "|") {
            let numbers = part.dropFirst().split(separator: " ").compactMap { Double($0) }
            let points = stride(from: 0, to: numbers.count - 1, by: 2).map { CGPoint(x: numbers[$0], y: numbers[$0 + 1]) }
            switch part.first {
            case "M": path.move(to: points[0], transform: turn)
            case "L": points.forEach { path.addLine(to: $0, transform: turn) }
            case "Q": path.addQuadCurve(to: points[1], control: points[0], transform: turn)
            case "C": path.addCurve(to: points[2], control1: points[0], control2: points[1], transform: turn)
            default: path.closeSubpath()
            }
        }
    }
}

extension EyeStyle {
    /// The eyes whose name or group holds every word of `search`; all of them for an empty search.
    static func matching(_ search: String) -> [EyeStyle] {
        let words = search.split(whereSeparator: \.isWhitespace)
        return all.filter { eye in words.allSatisfy { "\(eye.title) \(eye.group.rawValue)".localizedStandardContains($0) } }
    }
}
