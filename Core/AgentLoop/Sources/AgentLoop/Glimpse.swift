import CoreGraphics
import Foundation
import ImageIO
import StardiveProtocol

/// A picture of the screen in cells of about four points, to tell whether a look still holds
/// without reading all the elements again, which takes a phone many times longer.
struct Glimpse {
    static let columns = 96, rows = 208
    /// The status bar with its clock.
    private static let top = 11
    private static let threshold = 22
    private let pixels: [UInt8]

    init?(_ jpeg: Data?) {
        guard let jpeg, let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var pixels = [UInt8](repeating: 0, count: Self.columns * Self.rows * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: Self.columns, height: Self.rows, bitsPerComponent: 8,
                                          bytesPerRow: Self.columns * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.columns, height: Self.rows))
            return true
        }
        guard drawn else { return nil }
        self.pixels = pixels
    }

    private func differs(from other: Glimpse, at cell: Int) -> Bool {
        (0..<3).contains { abs(Int(pixels[cell * 4 + $0]) - Int(other.pixels[cell * 4 + $0])) > Self.threshold }
    }

    /// Whether both show the same screen. A blinking cursor or a small counter is no difference;
    /// `points`, given 0...1 across and down, have to look the same all around.
    func matches(_ other: Glimpse, around points: [(x: Double, y: Double)] = []) -> Bool {
        var changed = 0
        for cell in Self.top * Self.columns..<Self.columns * Self.rows where differs(from: other, at: cell) {
            changed += 1
            if changed > 40 { return false }
            let row = cell / Self.columns, column = cell % Self.columns
            for point in points where abs(point.x * Double(Self.columns) - Double(column)) <= 7 && abs(point.y * Double(Self.rows) - Double(row)) <= 7 {
                return false
            }
        }
        return true
    }
}
