import CoreGraphics
import ImageIO
import StardiveProtocol
import UniformTypeIdentifiers
import XCTest
@testable import AgentLoop

private func picture(_ shade: Double, mark: CGRect? = nil) -> Data {
    let context = CGContext(data: nil, width: 414, height: 896, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(red: shade, green: shade, blue: shade, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 414, height: 896))
    if let mark {
        context.setFillColor(red: 0.1, green: 0.7, blue: 0.2, alpha: 1)
        context.fill(CGRect(x: mark.minX, y: 896 - mark.maxY, width: mark.width, height: mark.height))
    }
    let data = NSMutableData(), output = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(output, context.makeImage()!, nil)
    CGImageDestinationFinalize(output)
    return data as Data
}

final class PictureSettlingTests: XCTestCase {
    private final class Phone: PhoneControl, @unchecked Sendable {
        var pictures: [Data]
        var taken = 0, reads = 0
        init(_ pictures: [Data]) { self.pictures = pictures }
        func glimpse() async throws -> Data? { taken += 1; return pictures.count > 1 ? pictures.removeFirst() : pictures.first }
        func observe(includeImage: Bool) async throws -> Observation { reads += 1; return Observation(jpeg: pictures.first, width: 414, height: 896, elements: []) }
        func perform(_ action: Action, decidedFrom observation: Observation) async throws {}
    }

    private let a = picture(0.9), b = picture(0.5), c = picture(0.2)

    private func settle(_ pictures: [Data], before: Data? = nil) async throws -> (taken: Int, reads: Int, seconds: Double) {
        let phone = Phone(pictures), clock = TestClock(), start = clock.now()
        _ = try await PictureSettling().settledLook(phone: phone, clock: clock, before: before)
        return (phone.taken, phone.reads, clock.now().timeIntervalSince(start))
    }

    func testTheControlsAreReadOnceHoweverLongItMoves() async throws {
        let still = try await settle([b], before: a), moving = try await settle([a, b, c, a, b], before: c)
        XCTAssertEqual(still.taken, 2)
        XCTAssertEqual(still.reads, 1)
        XCTAssertEqual(moving.reads, 1)
        XCTAssertGreaterThan(moving.taken, 4)
    }

    func testAnActionWithoutAnEffectYetIsWaitedFor() async throws {
        let late = try await settle([a, a, a, a, b], before: a)
        XCTAssertGreaterThanOrEqual(late.taken, 6, "saw the change and then two alike")
        let never = try await settle([a], before: a)
        XCTAssertEqual(never.seconds, 0.6, accuracy: 0.11)
    }

    func testAVideoIsNotWaitedForForever() async throws {
        let video = try await settle((0..<200).map { [a, b, c][$0 % 3] })
        XCTAssertLessThan(video.seconds, 1.7)
        XCTAssertEqual(video.reads, 1)
    }

    func testWhatCountsAsTheSameScreen() {
        let plain = Glimpse(picture(0.9))!
        let caret = Glimpse(picture(0.9, mark: CGRect(x: 100, y: 400, width: 3, height: 20)))!
        let button = Glimpse(picture(0.9, mark: CGRect(x: 350, y: 800, width: 40, height: 40)))!
        let clock = Glimpse(picture(0.9, mark: CGRect(x: 20, y: 5, width: 60, height: 30)))!
        XCTAssertTrue(caret.matches(plain))
        XCTAssertTrue(clock.matches(plain))
        XCTAssertFalse(button.matches(plain), "a Send button that appeared")
        XCTAssertFalse(caret.matches(plain, around: [(101 / 414, 410 / 896)]), "right where it would tap")
        XCTAssertTrue(caret.matches(plain, around: [(0.9, 0.9)]))
        XCTAssertNil(Glimpse(Data([1, 2, 3])))
        XCTAssertNil(Glimpse(nil))
    }
}
