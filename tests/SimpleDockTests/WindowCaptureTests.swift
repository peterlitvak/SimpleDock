import CoreGraphics
import Foundation
import Testing

@testable import SimpleDock

/// Verifies how the strip labels saved and unavailable images when fresh capture fails.
struct WindowCaptureTests {
    private let unavailableReason = "Image unavailable"
    private let frame = CGRect(x: 20, y: 20, width: 320, height: 180)

    @Test func reusesSavedImageForMinimizedAndHiddenWindows() throws {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let still = WindowStill(image: try #require(context.makeImage()), frame: frame)
        let minimized = PreviewImage.whenUnavailable(for: window(minimized: true), saved: still, reason: unavailableReason)
        let hidden = PreviewImage.whenUnavailable(for: window(hidden: true), saved: still, reason: unavailableReason)
        let remote = PreviewImage.whenUnavailable(
            for: window(space: WindowSpace(id: 3, number: 2, isCurrent: false)), saved: still, reason: unavailableReason
        )
        let visible = PreviewImage.whenUnavailable(for: window(), saved: still, reason: unavailableReason)

        #expect(minimized.still === still)
        #expect(hidden.still === still)
        #expect(remote.still === still)
        #expect(hidden.status == "Last seen image")
        #expect(visible.still == nil)
    }

    @Test func aColdWindowWithNoImageRemainsUnavailable() {
        let preview = PreviewImage.whenUnavailable(for: window(minimized: true), saved: nil, reason: unavailableReason)

        #expect(preview.still == nil)
        #expect(preview.status == unavailableReason)
    }

    @Test func fullSizePreviewPreservesNativeDetailBeyondTheThumbnailLimit() {
        let size = CGSize(width: 2_680, height: 1_040)
        #expect(CaptureDimensions.forWindow(size, pixelScale: 1, detail: .thumbnail) == .init(width: 2_048, height: 795))
        #expect(CaptureDimensions.forWindow(size, pixelScale: 1, detail: .fullSize) == .init(width: 2_680, height: 1_040))
        #expect(CaptureDimensions.forWindow(size, pixelScale: 2, detail: .fullSize) == .init(width: 5_360, height: 2_080))
    }

    @Test func exceptionallyLargePreviewsKeepTheirAspectRatioWithinTheImageBudget() throws {
        let dimensions = try #require(CaptureDimensions.forWindow(
            CGSize(width: 9_600, height: 4_800), pixelScale: 2, detail: .fullSize
        ))
        #expect(abs(dimensions.width - 2 * dimensions.height) <= 1)
        #expect(dimensions.width * dimensions.height < 24_010_000)
        #expect(CaptureDimensions.forWindow(.zero, pixelScale: 2, detail: .fullSize) == nil)
    }

    private func window(minimized: Bool = false, hidden: Bool = false, space: WindowSpace? = nil) -> ApplicationWindow {
        ApplicationWindow(
            id: UUID(), owner: WindowOwner(processID: 23, launchDate: nil), windowNumber: 7,
            title: "Draft", frame: frame, isMinimized: minimized, isHidden: hidden, space: space
        )
    }
}
