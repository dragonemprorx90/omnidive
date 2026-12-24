import Foundation
import StardiveProtocol

extension RunnerClient: PhoneControl {
    /// Reads the screen: the visible element tree (`page_source{visible_only: true}`) and, when
    /// `includeImage` is true, a JPEG at one pixel per point fetched at the same time. Elements are
    /// chosen, labelled and numbered as `ElementList` describes. `capturedAt` is when the requests
    /// were sent. When the runner refuses the tree twice, the look is `unreadable` and has only the image.
    public func observe(includeImage: Bool) async throws -> Observation {
        let sentAt = Date()
        async let page = call("page_source", Self.visibleTree)
        let image = includeImage ? try await screenshot() : nil
        var tree: [String: JSONValue]
        do {
            do { tree = try await page } catch RunnerError.rpc {
                // An app that is just opening, or moves all the time, can refuse to be read.
                try await Task.sleep(for: .milliseconds(400))
                tree = try await call("page_source", Self.visibleTree)
            }
        } catch RunnerError.rpc {
            // Enough to answer a question. The next look tries again.
            let screen = try await screen(root: nil)
            var look = Observation(jpeg: image?.jpeg, width: screen.width, height: screen.height, elements: [], capturedAt: sentAt)
            look.unreadable = true
            return look
        }
        // After a long feed, iCTRL can suppress the whole tree for a minute, even
        // after navigating away. A cap above 200 opts out; bound depth instead.
        if tree["tree_growth"]?.boolValue == true, tree["source"]?.stringValue == "",
           let app = tree["bundle_id"]?.stringValue, !app.isEmpty {
            try Task.checkCancellation()
            let controls = try await call("page_source", Self.visibleTree.merging(["max_children": 201, "max_depth": 18]) { $1 })
            guard controls["bundle_id"]?.stringValue == app else {
                throw RunnerError.invalidResponse("The app changed while reading controls.")
            }
            tree = controls
        }
        guard let source = tree["source"]?.stringValue else {
            throw RunnerError.invalidResponse("page_source returned no tree text")
        }
        let nodes = PageSource.parse(source)
        let screen = try await screen(root: nodes.first { $0.kind == "Application" })
        // iCTRL uses the same cached dimensions to resize screenshots and validate taps.
        // After rotation those can disagree with the live accessibility tree.
        if let width = image?.width, let height = image?.height,
           width != screen.width || height != screen.height {
            throw RunnerError.invalidResponse("Screen and runner dimensions disagree. Return to the previous orientation or restart iCTRL.")
        }
        return Observation(
            jpeg: image?.jpeg, width: screen.width, height: screen.height,
            elements: ElementList.elements(from: nodes, screen: screen),
            appBundleID: tree["bundle_id"]?.stringValue ?? "",
            keyboardVisible: tree["keyboard"]?["visible"]?.boolValue ?? nodes.contains { $0.kind == "Keyboard" },
            capturedAt: sentAt)
    }

    /// Where a list stands is not used here, and working it out reads the whole screen a second
    /// time: 0.37 s of a 1.2 s read on an iPhone XR. Runners without the option ignore it.
    static let visibleTree: [String: JSONValue] = ["visible_only": true, "scroll_position": false]

    /// Sends one action and returns as soon as the runner has performed it. Every gesture passes
    /// `settle: false`: the agent loop decides when the screen has settled.
    ///
    /// - `tap(element:)` taps the centre of that element's listed (on-screen) frame in `observation`.
    /// - `enter` sends the focused field's Return, Search or Send key through `type`'s `submit`.
    /// - `swipe` up and down page through content, as the runner advises (`page`, a precise
    ///   screenful with no momentum); up means the finger moves up, so it reveals what is below.
    ///   Left and right swipe across the middle of the screen, over 60% of its width.
    /// - `open(app:)` resolves the name to a bundle id with `resolve_app`, preferring a result
    ///   whose name matches exactly, and launches it; when nothing resolves, the name itself is
    ///   launched as a bundle id. A locked phone opens no app: then this throws `phoneLocked`.
    /// - `wait` sleeps here without calling the runner, for at most a day; NaN or a negative number
    ///   of seconds returns at once.
    ///
    /// - Throws: `RunnerError.unknownElement` for a number `observation` does not list,
    ///   `RunnerError.phoneLocked` for `open` on a locked phone, and `RunnerError.notAPhoneAction`
    ///   for `confirm`, `say` and `done`.
    public func perform(_ action: Action, decidedFrom observation: Observation) async throws {
        switch action {
        case .tap, .tapPoint:
            try await tap([try point(of: action, in: observation)], width: observation.width)
        case .hold:
            let point = try point(of: action, in: observation)
            try await uncover(point.y, width: observation.width)
            _ = try await call("long_press", ["x": .number(point.x), "y": .number(point.y), "duration": 1])
        case .type(let text):
            // The optional append warning needs a full accessibility query that can hang the composer.
            _ = try await call("type", ["text": .string(text), "check_existing": false, "settle": false])
        case .enter:
            _ = try await call("type", ["text": "", "submit": true, "settle": false])
        case .swipe(let direction):
            try await swipe(direction, width: observation.width, height: observation.height)
        case .drag(let x, let y, let toX, let toY):
            try await uncover(y, width: observation.width)
            _ = try await call("drag", ["from_x": .number(x), "from_y": .number(y), "to_x": .number(toX), "to_y": .number(toY), "settle": false])
        case .home:
            _ = try await call("home")
        case .open(let app) where action.link != nil:
            try await open(action.link!, name: app)
        case .open(let app):
            try await launch(bundleID(forApp: app) ?? app, name: app)
        case .wait(let seconds):
            try await Task.sleep(nanoseconds: Self.nanoseconds(waiting: seconds))
        case .confirm:
            throw RunnerError.notAPhoneAction("confirm")
        case .say:
            throw RunnerError.notAPhoneAction("say")
        case .remember, .forget, .learn:
            throw RunnerError.notAPhoneAction("memory")
        case .watch:
            throw RunnerError.notAPhoneAction("watch")
        case .done:
            throw RunnerError.notAPhoneAction("done")
        }
    }

    /// How long `wait` sleeps for `seconds` a model asked for: nothing for NaN or a negative number,
    /// and at most a day, so any value (`wait inf` included) converts to nanoseconds without trapping.
    static func nanoseconds(waiting seconds: Double) -> UInt64 {
        guard seconds > 0 else { return 0 }
        return UInt64(min(seconds, 86_400) * 1_000_000_000)
    }

    public func glimpse() async throws -> Data? { try await screenshot().jpeg }

    /// The screen at two pixels a point, sharp enough to read small text from.
    public func picture() async throws -> Data { try await screenshot(scale: 2).jpeg }

    /// Moves one finger along 2 to 64 points, the same time for each stretch. A repeated point is a rest.
    public func trace(_ points: [(x: Double, y: Double)], seconds: Double) async throws {
        guard let first = points.first, points.count >= 2 else { return }
        let width = try await screen(root: nil).width
        try await uncover(first.y, width: width)
        _ = try await call("drag", ["points": .array(points.map { .object(["x": .number($0.x), "y": .number($0.y)]) }),
                                    "duration": .number(min(10, max(0.1, seconds))), "settle": false])
    }

    private func screenshot(scale: Double = 1) async throws -> (jpeg: Data, width: Double?, height: Double?) {
        let shot = try await call("screenshot", ["format": "jpeg", "scale": .number(scale), "quality": 0.5])
        guard let encoded = shot["data"]?.stringValue, let jpeg = Data(base64Encoded: encoded) else {
            throw RunnerError.invalidResponse("screenshot returned no base64 image data")
        }
        return (jpeg, shot["point_width"]?.doubleValue, shot["point_height"]?.doubleValue)
    }

    /// Sends all the taps in one `tap_points` call, in order.
    ///
    /// - Throws: `RunnerError.unknownElement` for a number `observation` does not list and
    ///   `RunnerError.notAPhoneAction` for anything that is not a tap, before any tap is sent.
    public func perform(taps: [Action], decidedFrom observation: Observation) async throws {
        try await tap(try taps.map { try point(of: $0, in: observation) }, width: observation.width)
    }

    /// Where a tap lands: the centre of the element's listed (on-screen) frame, or the point given.
    private func point(of action: Action, in observation: Observation) throws -> (x: Double, y: Double) {
        switch action {
        case .tap(let index), .hold(let index):
            guard let element = observation.element(index) else {
                throw RunnerError.unknownElement(index, listed: observation.elements.count)
            }
            return (element.centerX, element.centerY)
        case .tapPoint(let x, let y):
            return (x, y)
        default:
            throw RunnerError.notAPhoneAction("\(action) among taps")
        }
    }

    /// Taps the points in order. `tap_points` is Stardive's addition to the runner: bare touches
    /// in one request, with none of the screen reads its `tap` makes around every touch (what is
    /// under the point, system alerts, the app in front), which cost more than the touch. This
    /// client reads the screen itself before and after. A runner without it gets `tap` calls.
    private func tap(_ points: [(x: Double, y: Double)], width: Double) async throws {
        guard let highest = points.map(\.y).min() else { return }
        try await uncover(highest, width: width)
        if !lacksTapPoints {
            do {
                _ = try await call("tap_points", ["points": .array(points.map { .array([.number($0.x), .number($0.y)]) })])
                return
            } catch RunnerError.rpc(code: Self.methodNotFound, message: _) {
                lacksTapPoints = true
            }
        }
        for point in points {
            _ = try await call("tap", ["x": .number(point.x), "y": .number(point.y), "settle": false])
        }
    }

    /// Flicks the assistant's own card away when a touch at `y` would land on it and open OmniDive instead.
    private func uncover(_ y: Double, width: Double) async throws {
        guard y < 200, Date() < coveredUntil else { return }
        coveredUntil = .distantPast
        do {
            _ = try await call("drag", ["from_x": .number(width / 2), "from_y": 90, "to_x": .number(width / 2), "to_y": 5, "settle": false])
        } catch is RunnerError {}
        try await Task.sleep(for: .milliseconds(350))
    }

    /// JSON-RPC's code for a method the server does not have.
    private static let methodNotFound = -32601

    private func swipe(_ direction: SwipeDirection, width: Double, height: Double) async throws {
        switch direction {
        case .up:
            _ = try await call("page", ["direction": "down", "settle": false])
        case .down:
            _ = try await call("page", ["direction": "up", "settle": false])
        case .left, .right:
            let startX = direction == .left ? width * 0.8 : width * 0.2
            _ = try await call("swipe", ["direction": .string(direction.rawValue), "x": .number(startX),
                                         "y": .number(height / 2), "distance": .number(width * 0.6),
                                         "settle": false])
        }
    }

    /// Opens the app. The runner reports a refused open as a wrong or missing bundle id, which is
    /// also what it says on a locked phone; so after a refusal this asks `is_locked`, and throws
    /// `phoneLocked` when it is and `AppNotOpened` when not. Any other failure is passed on as it came.
    private func launch(_ bundleID: String, name: String) async throws {
        do {
            _ = try await call("launch_app", ["bundle_id": .string(bundleID)])
        } catch let refusal as RunnerError {
            guard case .rpc(_, let message) = refusal else { throw refusal }
            guard (try? await call("is_locked"))?["locked"]?.boolValue == true else {
                throw message.hasPrefix("Could not open") ? AppNotOpened(app: name) : refusal
            }
            throw RunnerError.phoneLocked
        }
    }

    private func open(_ link: URL, name: String) async throws {
        // These install software or read files rather than show a page.
        guard !["itms-services", "javascript", "data", "file"].contains(link.scheme?.lowercased()) else { throw AppNotOpened(app: name) }
        do {
            _ = try await call("open_url", ["url": .string(link.absoluteString)])
        } catch RunnerError.rpc(_, let message) where message.hasPrefix("Could not open") {
            throw AppNotOpened(app: name)
        }
    }

    /// The bundle id `resolve_app` finds for an app name, or nil when the lookup finds nothing or
    /// fails on the phone (for example an App Store search that timed out).
    private func bundleID(forApp name: String) async throws -> String? {
        // The lookup also searches the App Store, where "Camera" finds somebody else's app first.
        if let known = KnownApps.bundleIDs[name.lowercased()] { return known }
        let resolved: [String: JSONValue]
        do {
            resolved = try await call("resolve_app", ["text": .string(name)])
        } catch RunnerError.rpc {
            return nil
        }
        let apps = resolved["apps"]?.arrayValue ?? []
        let exact = apps.first { $0["name"]?.stringValue?.caseInsensitiveCompare(name) == .orderedSame }
        guard let bundleID = (exact ?? apps.first)?["bundle_id"]?.stringValue, !bundleID.isEmpty else { return nil }
        return bundleID
    }
}
