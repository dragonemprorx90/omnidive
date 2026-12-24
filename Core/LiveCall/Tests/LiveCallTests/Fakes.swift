import CoreGraphics
import Foundation
import ImageIO
import StardiveProtocol
import UniformTypeIdentifiers
@testable import LiveControl

func jpeg(_ shade: Double, sideways: Bool = false) -> Data {
    let context = CGContext(data: nil, width: sideways ? 896 : 414, height: sideways ? 414 : 896, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(red: shade, green: shade, blue: shade, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 414, height: 896))
    let data = NSMutableData()
    let output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(output, context.makeImage()!, nil)
    CGImageDestinationFinalize(output)
    return data as Data
}

func button(_ index: Int, _ label: String, x: Double, y: Double, width: Double = 60, height: Double = 40, kind: String = "Button") -> ScreenElement {
    ScreenElement(index: index, kind: kind, label: label, x: x, y: y, width: width, height: height)
}

/// A phone with one screen after another; each touch goes to the next.
final class FakeLivePhone: LivePhone, @unchecked Sendable {
    private let lock = NSLock()
    private var number = 0
    private var log: [String] = []
    let screens: [[ScreenElement]]
    let delays: (picture: Double, controls: Double, touch: Double)
    var pictureFails = false
    var isSideways = false
    /// While true every picture differs from the last, like a video.
    var restless = false
    private var taken = 0
    private let pictures = [0.9, 0.1, 0.5, 0.75, 0.3].map { jpeg($0) }

    init(_ screens: [[ScreenElement]] = [[]], delays: (picture: Double, controls: Double, touch: Double) = (0.005, 0.005, 0.005)) {
        self.screens = screens
        self.delays = delays
    }

    var done: [String] { lock.withLock { log } }
    private func next(_ what: String) { lock.withLock { log.append(what); number += 1 } }

    func picture() async throws -> Data {
        let (now, count) = lock.withLock { taken += 1; return (number, taken) }
        try await Task.sleep(for: .seconds(delays.picture))
        if pictureFails { throw LiveRefusal("no picture") }
        if isSideways { return jpeg(0.5, sideways: true) }
        return pictures[(restless ? count : now) % pictures.count]
    }

    private(set) var reads = 0
    var hasGlimpse = true
    func glimpse() async throws -> Data? { hasGlimpse ? try await picture() : nil }

    func observe(includeImage: Bool) async throws -> Observation {
        lock.withLock { reads += 1 }
        // The runner does one thing at a time.
        try await Task.sleep(for: .seconds(delays.controls + (includeImage ? delays.picture : 0)))
        let now = lock.withLock { number }
        return Observation(jpeg: includeImage ? pictures[now % pictures.count] : nil, width: 414, height: 896, elements: screens[min(now, screens.count - 1)], appBundleID: "test")
    }

    func perform(_ action: Action, decidedFrom observation: Observation) async throws {
        try await Task.sleep(for: .seconds(delays.touch))
        switch action {
        case .tapPoint(let x, let y): next("tap \(Int(x)),\(Int(y))")
        case .type(let text): next("type \(text)")
        case .enter: next("enter")
        case .home: next("home")
        case .open(let app):
            if app == "Missing" { throw AppNotOpened(app: app) }
            next("open \(app)")
        default: next("\(action)")
        }
    }

    func trace(_ points: [(x: Double, y: Double)], seconds: Double) async throws {
        try await Task.sleep(for: .seconds(delays.touch))
        next("trace \(Int(points[0].x)),\(Int(points[0].y)) to \(Int(points.last!.x)),\(Int(points.last!.y)) in \(String(format: "%.2f", seconds))")
    }
}

final class FakeLine: LiveLine, @unchecked Sendable {
    let messages: AsyncStream<Data>
    let input: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var replies: [[String: Any]] = []
    private var shownCount = 0
    init() { (messages, input) = AsyncStream.makeStream() }

    var pictures: Int { lock.withLock { shownCount } }
    /// id to status, for every command answered so far.
    var results: [String: String] {
        lock.withLock {
            var found: [String: String] = [:]
            for reply in replies { for one in reply["results"] as! [[String: Any]] { found[one["command_id"] as! String] = one["status"] as? String } }
            return found
        }
    }
    func send(_ message: Data) -> Bool {
        lock.withLock { replies.append(try! JSONSerialization.jsonObject(with: message) as! [String: Any]) }
        return true
    }
    func show(_ picture: LivePicture) { lock.withLock { shownCount += 1 } }

    func say(_ event: [String: Any]) { input.yield(try! JSONSerialization.data(withJSONObject: event)) }
    func command(_ commands: (String, [String: Any])...) {
        say(["type": "computer.commands", "updates": commands.map { ["op": "ready", "command_id": $0.0, "command": $0.1] as [String: Any] }])
    }
}
