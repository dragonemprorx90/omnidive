import Foundation
import StardiveProtocol

/// Decides when the screen has stopped moving after a batch of actions, so the next look shows
/// the result and not an animation in flight.
public protocol ScreenSettling: Sendable {
    /// Returns once the screen has settled, or once the strategy gives up waiting. Throws only
    /// what `phone` or `clock` throw.
    func waitUntilSettled(phone: any PhoneControl, clock: any AgentClock) async throws

    /// Returns a look, with its image, at the settled screen. The default waits with
    /// `waitUntilSettled` and then looks; a strategy that can make the look part of the waiting
    /// saves a round trip to the phone.
    func settledLook(phone: any PhoneControl, clock: any AgentClock) async throws -> Observation

    /// The same, knowing the picture from before the action. A strategy may use it to tell an action
    /// that has not shown its effect yet from one that is over.
    func settledLook(phone: any PhoneControl, clock: any AgentClock, before: Data?) async throws -> Observation
}

extension ScreenSettling {
    public func settledLook(phone: any PhoneControl, clock: any AgentClock, before: Data?) async throws -> Observation {
        try await settledLook(phone: phone, clock: clock)
    }

    public func settledLook(phone: any PhoneControl, clock: any AgentClock) async throws -> Observation {
        try await waitUntilSettled(phone: phone, clock: clock)
        return try await phone.observe(includeImage: true)
    }
}

/// Settled means two consecutive element lists are equal.
///
/// Waits `pollInterval`, reads the elements without an image, and repeats until a read matches
/// the one before it or the next wait would end after `timeout`. The first wait gives the
/// screen time to start changing, so an action whose effect has not begun is not mistaken for
/// one that had none.
public struct ElementListSettling: ScreenSettling {
    public var timeout: TimeInterval
    public var pollInterval: TimeInterval
    /// The wait before the first look of `settledLook`. It can be short: the read that has to match that
    /// look comes a whole picture later, so a change that starts late is still seen.
    public var firstWait: TimeInterval

    public init(timeout: TimeInterval = 1.5, pollInterval: TimeInterval = 0.15, firstWait: TimeInterval = 0.05) {
        self.firstWait = firstWait
        self.timeout = timeout
        self.pollInterval = pollInterval
    }

    public func waitUntilSettled(phone: any PhoneControl, clock: any AgentClock) async throws {
        let deadline = clock.now().addingTimeInterval(timeout)
        var previous: [ScreenElement]?
        while clock.now().addingTimeInterval(pollInterval) <= deadline {
            try await clock.sleep(seconds: pollInterval)
            let elements = try await phone.observe(includeImage: false).elements
            if elements == previous { return }
            previous = elements
        }
    }

    /// Looks after `firstWait` and keeps that look if the element list read straight
    /// after it is the same: most taps change the screen within that time or not at all, and
    /// then the look that confirms the screen is still is the look the model gets. Otherwise
    /// the screen was moving: it keeps looking, with the image, every `pollInterval` until a
    /// look matches the read before it, and returns that look, or the last one when the next
    /// wait would end after `timeout`. So the look that finds the screen still is always the
    /// one returned, and no further look follows it.
    public func settledLook(phone: any PhoneControl, clock: any AgentClock) async throws -> Observation {
        let deadline = clock.now().addingTimeInterval(timeout)
        try await clock.sleep(seconds: firstWait)
        var look = try await phone.observe(includeImage: true)
        var latest = try await phone.observe(includeImage: false).elements
        if latest == look.elements { return look }
        var looked = false
        while clock.now().addingTimeInterval(pollInterval) <= deadline {
            try await clock.sleep(seconds: pollInterval)
            look = try await phone.observe(includeImage: true)
            looked = true
            if look.elements == latest { return look }
            latest = look.elements
        }
        // Out of time. Without a pass through the loop, the look is older than the last read.
        return looked ? look : try await phone.observe(includeImage: true)
    }
}

/// Settled means two pictures in a row are alike; the elements are read once, after that.
///
/// Reading the elements takes an older iPhone one or two seconds, a picture a fraction of that.
/// `ElementListSettling` reads them at least twice. Where the phone has no quick picture, it is used instead.
public struct PictureSettling: ScreenSettling {
    /// How long the screen may go on moving before it is read all the same: a video never rests.
    public var timeout: TimeInterval
    /// How long an action may take to show any effect.
    public var patience: TimeInterval
    public var pause: TimeInterval
    private let fallback = ElementListSettling()

    public init(timeout: TimeInterval = 1.5, patience: TimeInterval = 0.6, pause: TimeInterval = 0.05) {
        self.timeout = timeout
        self.patience = patience
        self.pause = pause
    }

    public func waitUntilSettled(phone: any PhoneControl, clock: any AgentClock) async throws {
        if try await !rests(phone: phone, clock: clock, before: nil) { try await fallback.waitUntilSettled(phone: phone, clock: clock) }
    }

    public func settledLook(phone: any PhoneControl, clock: any AgentClock) async throws -> Observation {
        try await settledLook(phone: phone, clock: clock, before: nil)
    }

    public func settledLook(phone: any PhoneControl, clock: any AgentClock, before: Data?) async throws -> Observation {
        guard try await rests(phone: phone, clock: clock, before: before) else { return try await fallback.settledLook(phone: phone, clock: clock) }
        return try await phone.observe(includeImage: true)
    }

    /// False when the phone has no quick picture.
    private func rests(phone: any PhoneControl, clock: any AgentClock, before: Data?) async throws -> Bool {
        let start = clock.now(), old = Glimpse(before)
        try await clock.sleep(seconds: pause)
        guard var last = Glimpse(try await phone.glimpse()) else { return false }
        while clock.now().timeIntervalSince(start) < timeout {
            try await clock.sleep(seconds: pause)
            guard let next = Glimpse(try await phone.glimpse()) else { return false }
            let nothingYet = old.map { next.matches($0) } == true && clock.now().timeIntervalSince(start) < patience
            if next.matches(last), !nothingYet { return true }
            last = next
        }
        return true
    }
}
