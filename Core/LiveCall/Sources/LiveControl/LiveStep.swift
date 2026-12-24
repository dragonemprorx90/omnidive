// Part of OmniDive (2026). `LiveCursor` is adapted from Skydive for iOS (JuanQuenga/skydive-ios,
// Apache-2.0), Examples/CellUseDemo/GlideCommands.swift: the same command vocabulary, but whole
// drags, long presses, any app, any language and longer texts, for a runner that can do them.
import Foundation

/// A place on the screen, 0...1 across and down.
public struct Spot: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

/// One command of the live model, in terms of a phone.
public enum LiveStep: Equatable, Sendable {
    case tap(Spot, times: Int)
    case hold(Spot, seconds: Double)
    /// `rest` is how long the finger stays down before it moves: icons need it, lists don't.
    case drag([Spot], rest: Double)
    /// Moves a list by a share of the screen, without momentum. Positive shows what is further down.
    case scroll(Double)
    case type(String)
    case enter
    case home
    case search
    case open(String)
    case remember(String)
    case wait(Double)
    /// A command that only moves the cursor or asks for a look.
    case nothing
    case reply(String)
    case help(String)
    /// The model says something was done, which the user can see.
    case silent
    case confirm
    case hangUp
}

public struct LiveRefusal: Error, Equatable {
    public let reason: String
    public init(_ reason: String) { self.reason = reason }
}

/// Turns the mouse commands the service sends into steps. It remembers where the cursor is and whether its button is down.
public struct LiveCursor: Sendable {
    public let width: Int
    public let height: Int
    private var at: Spot?
    private var path: [Spot] = []
    private var pressedAt = 0.0
    private var movedAt: Double?

    static let longestText = 2000

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public var isPressed: Bool { !path.isEmpty }

    /// Lets go of the button without doing anything.
    public mutating func letGo() { path = []; movedAt = nil }

    /// - Parameter now: seconds, to tell a long press from a tap.
    public mutating func decode(_ command: [String: Any], now: Double) throws -> LiveStep {
        guard (command["modifiers"] as? [Any] ?? []).isEmpty else { throw LiveRefusal("keys held down are not possible on an iPhone") }
        let kind = command["type"] as? String ?? ""
        if isPressed {
            switch kind {
            case "computer.move":
                let to = try spot(command["x"], command["y"], from: at)
                if movedAt == nil { movedAt = now }
                path.append(to)
                at = to
                return .nothing
            case "computer.release":
                let points = path, rest = (movedAt ?? now) - pressedAt
                letGo()
                let far = points.contains { abs($0.x - points[0].x) > 0.01 || abs($0.y - points[0].y) > 0.01 }
                if far { return .drag(points, rest: min(2, max(0, rest))) }
                return rest >= 0.4 ? .hold(points[0], seconds: min(5, max(0.6, rest))) : .tap(points[0], times: 1)
            case "computer.wait", "computer.sleep", "computer.inspect": break
            default:
                letGo()
                throw LiveRefusal("a drag was not finished")
            }
        }
        switch kind {
        case "computer.move":
            at = try spot(command["x"], command["y"], from: at)
            return .nothing
        case "computer.click":
            let target = try spot(command["x"], command["y"], from: at)
            at = target
            switch command["button"] as? String ?? "left" {
            case "left":
                let times = (command["count"] ?? command["clicks"]) as? Int ?? 1
                guard (1...3).contains(times) else { throw LiveRefusal("too many clicks") }
                return .tap(target, times: times)
            // What a right click is for, a long press does on an iPhone.
            case "right": return .hold(target, seconds: 1)
            default: throw LiveRefusal("no such button")
            }
        case "computer.drag", "computer.hold":
            guard (command["button"] ?? command["key"]) as? String ?? "left" == "left" else { throw LiveRefusal("no such button") }
            let origin = command["from"] as? [String: Any]
            let start = try spot(origin?["x"], origin?["y"], from: at)
            let end = command["to"] as? [String: Any] ?? command
            at = start
            guard end["x"] != nil || end["y"] != nil else {
                path = [start]
                pressedAt = now
                movedAt = nil
                return .nothing
            }
            let to = try spot(end["x"], end["y"], from: start)
            at = to
            return .drag([start, to], rest: 0)
        case "computer.release":
            return .nothing
        case "computer.scroll":
            let across = (command["dx"] ?? command["delta_x"]) as? Double ?? 0
            let down = (command["dy"] ?? command["delta_y"] ?? command["y"]) as? Double ?? 0
            guard across.isFinite, down.isFinite, across != 0 || down != 0 else { throw LiveRefusal("nothing to scroll") }
            if abs(across) > abs(down) {
                let sides = [Spot(0.8, 0.5), Spot(0.2, 0.5)]
                return .drag(across < 0 ? sides : sides.reversed(), rest: 0)
            }
            let share = abs(down) <= 3 ? 0.08 : abs(down) <= 12 ? 0.25 : 0.6
            return .scroll(down < 0 ? share : -share)
        case "computer.press", "computer.hotkey":
            return try key(command)
        case "computer.text":
            return try text(command["text"] as? String ?? "")
        case "computer.wait", "computer.sleep":
            let seconds = (command["duration"] ?? command["seconds"]) as? Double ?? ((command["ms"] as? Double ?? 250) / 1000)
            return .wait(seconds.isFinite ? min(2, max(0, seconds)) : 0)
        case "computer.inspect", "computer.annotations.clear":
            return .nothing
        case "computer.ink":
            return try note(command)
        case "computer.confirm": return .confirm
        case "computer.hangup": return .hangUp
        default: throw LiveRefusal("unknown command")
        }
    }

    private func spot(_ x: Any?, _ y: Any?, from previous: Spot?) throws -> Spot {
        func part(_ value: Any?, _ before: Double?, _ size: Int) throws -> Double {
            guard let value else {
                guard let before else { throw LiveRefusal("no position") }
                return before
            }
            let axis = value as? [String: Any]
            var pixels = value as? Double ?? axis?["absolute"] as? Double
            if let by = axis?["relative"] as? Double, let before { pixels = before * Double(size) + by }
            guard let pixels, pixels.isFinite, pixels >= 0, pixels < Double(size) else { throw LiveRefusal("off the screen") }
            return pixels / Double(size)
        }
        return Spot(try part(x, previous?.x, width), try part(y, previous?.y, height))
    }

    private func key(_ command: [String: Any]) throws -> LiveStep {
        let keys = command["keys"] as? [String] ?? []
        guard keys.count <= 1 else { throw LiveRefusal("keyboard shortcuts are not possible on an iPhone") }
        if let character = command["character"] as? String {
            guard character.count == 1 else { throw LiveRefusal("one character at a time") }
            return try text(character)
        }
        switch (command["name"] as? String ?? command["key"] as? String ?? keys.first ?? "").lowercased() {
        case "home", "show_desktop": return .home
        case "spotlight": return .search
        case "enter", "return": return .enter
        case let other: throw LiveRefusal("no \(other.prefix(20)) key")
        }
    }

    /// Text in double brackets is for OmniDive itself and is never typed.
    private func text(_ text: String) throws -> LiveStep {
        if text.hasPrefix("[[") {
            guard text.hasSuffix("]]"), let colon = text.firstIndex(of: ":") else { throw LiveRefusal("unknown request") }
            let value = text[text.index(after: colon)...].dropLast(2).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count <= 300 else { throw LiveRefusal("unknown request") }
            switch text.dropFirst(2).prefix(while: { $0 != ":" }).lowercased() {
            case "open": return .open(value)
            case "remember": return .remember(value)
            default: throw LiveRefusal("unknown request")
            }
        }
        guard !text.isEmpty, text.count <= Self.longestText else { throw LiveRefusal("nothing to type, or too much") }
        return .type(text)
    }

    private func note(_ command: [String: Any]) throws -> LiveStep {
        let ink = command["ink"] as? [String: Any] ?? command
        guard let tool = (ink["tool"] ?? command["tool"]) as? String, ["text", "text1"].contains(tool.lowercased()),
              let raw = (ink["text"] ?? command["text"]) as? String else { throw LiveRefusal("drawing is not possible") }
        let text = String(String.UnicodeScalarView(raw.unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0)
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .silent }
        if text.lowercased().hasPrefix("[done]") { return .silent }
        if text.lowercased().hasPrefix("[help]") { return .help(text.dropFirst(6).trimmingCharacters(in: .whitespacesAndNewlines)) }
        return .reply(text)
    }
}
