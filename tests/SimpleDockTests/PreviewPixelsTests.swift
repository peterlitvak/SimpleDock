import CoreGraphics
import Testing

@testable import SimpleDock

/// Exercises the difference between a blank surface and an image with visible content.
struct PreviewPixelsTests {
    @Test func blankAndUniformImagesAreUnavailable() throws {
        let context = try makeContext()
        let transparent = try #require(context.makeImage())
        #expect(!PreviewPixels.containsDetail(in: transparent))

        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        let solid = try #require(context.makeImage())
        #expect(!PreviewPixels.containsDetail(in: solid))
    }

    @Test func aVisiblePatternIsUsable() throws {
        let context = try makeContext()
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 12, height: 24))
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 12, y: 0, width: 12, height: 24))
        let image = try #require(context.makeImage())

        #expect(PreviewPixels.containsDetail(in: image))
    }

    private func makeContext() throws -> CGContext {
        try #require(CGContext(
            data: nil,
            width: 24,
            height: 24,
            bitsPerComponent: 8,
            bytesPerRow: 24 * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
    }
}
