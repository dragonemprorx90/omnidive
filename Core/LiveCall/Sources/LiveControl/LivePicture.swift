// Part of OmniDive (2026). Adapted from Skydive for iOS (JuanQuenga/skydive-ios, Apache-2.0),
// Examples/CellUseDemo/SkydiveRenderer.swift.
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// One picture of the phone's screen, ready to be sent as video. Written once, then only read.
public struct LivePicture: @unchecked Sendable {
    public let pixels: CVPixelBuffer
    /// When the phone was asked for it.
    public let asked: Double
    fileprivate let sample: [UInt8]

    /// The share of the screen that differs, 0...1. The clock at the top is left out.
    public func difference(from other: LivePicture) -> Double {
        guard sample.count == other.sample.count, !sample.isEmpty else { return 1 }
        var changed = 0
        for index in stride(from: 0, to: sample.count, by: 4) where
            abs(Int(sample[index]) - Int(other.sample[index])) > 24
            || abs(Int(sample[index + 1]) - Int(other.sample[index + 1])) > 24
            || abs(Int(sample[index + 2]) - Int(other.sample[index + 2])) > 24 { changed += 1 }
        return Double(changed) / Double(sample.count / 4)
    }
}

/// Turns the runner's JPEGs into video frames, off the main thread.
public actor LiveDarkroom {
    public let width: Int
    public let height: Int
    private var pool: CVPixelBufferPool?

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public func develop(_ jpeg: Data, asked: Double) -> LivePicture? {
        guard let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.height > image.width else { return nil }
        if pool == nil {
            CVPixelBufferPoolCreate(nil, nil, [
                kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            ] as CFDictionary, &pool)
        }
        var made: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let pixels = made,
              CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        let rowBytes = CVPixelBufferGetBytesPerRow(pixels)
        guard let base = CVPixelBufferGetBaseAddress(pixels),
              let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: rowBytes,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // Every 6th pixel tells a moving screen from a still one, even when only a switch turned.
        var sample = [UInt8]()
        sample.reserveCapacity(width * height / 9)
        for y in stride(from: height / 18, to: height, by: 6) {
            for x in stride(from: 0, to: width, by: 6) {
                let offset = y * rowBytes + x * 4
                sample.append(base.load(fromByteOffset: offset, as: UInt8.self))
                sample.append(base.load(fromByteOffset: offset + 1, as: UInt8.self))
                sample.append(base.load(fromByteOffset: offset + 2, as: UInt8.self))
                sample.append(255)
            }
        }
        return LivePicture(pixels: pixels, asked: asked, sample: sample)
    }
}
