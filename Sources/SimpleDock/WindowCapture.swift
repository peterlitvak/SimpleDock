import CoreGraphics
import Foundation
import ScreenCaptureKit

/// Holds a still together with the desktop bounds it represents.
final class WindowStill: Sendable {
    let image: CGImage
    let frame: CGRect

    init(image: CGImage, frame: CGRect) {
        self.image = image
        self.frame = frame
    }
}

/// Shows where a tile's image came from and whether it is available.
enum PreviewImage: Sendable {
    case loading
    case captured(WindowStill)
    case lastSeen(WindowStill)
    case unavailable(String)

    /// Preserves a prior frame only for the same window while it is off the visible desktop.
    static func whenUnavailable(for window: ApplicationWindow, saved: WindowStill?, reason: String) -> Self {
        if window.isMinimized == true || window.isHidden || window.space?.isCurrent == false, let saved {
            return .lastSeen(saved)
        }
        return .unavailable(reason)
    }

    var still: WindowStill? {
        switch self {
        case let .captured(still), let .lastSeen(still): still
        case .loading, .unavailable: nil
        }
    }

    var status: String {
        switch self {
        case .loading: "Reading image…"
        case .captured: "Captured image"
        case .lastSeen: "Last seen image"
        case let .unavailable(reason): reason
        }
    }
}

/// A selectable window and the result of its independent capture attempt.
struct WindowPreview: Sendable {
    let window: ApplicationWindow
    let picture: PreviewImage
    var captureNumber: CGWindowID? = nil

    var frame: CGRect? { window.frame ?? picture.still?.frame }
}

/// Converts window points to output pixels while bounding memory for capture.
struct CaptureDimensions: Equatable {
    enum Detail {
        case thumbnail
        case fullSize
    }

    private static let thumbnailMaximumEdge: CGFloat = 2_048
    private static let fullSizePixelBudget: CGFloat = 24_000_000

    let width: Int
    let height: Int

    /// Full-size previews use the source's native scale up to the still-image budget.
    static func forWindow(_ size: CGSize, pixelScale: CGFloat, detail: Detail) -> Self? {
        let area = size.width * size.height
        guard size.width > 0, size.height > 0, area > 0, area.isFinite else { return nil }
        let nativeScale = pixelScale.isFinite && pixelScale > 0 ? pixelScale : 1
        let limit = switch detail {
        case .thumbnail: thumbnailMaximumEdge / max(size.width, size.height)
        case .fullSize: sqrt(fullSizePixelBudget / area)
        }
        let scale = min(nativeScale, limit)
        guard let width = Int(exactly: (size.width * scale).rounded()),
              let height = Int(exactly: (size.height * scale).rounded()) else { return nil }
        return Self(width: max(1, width), height: max(1, height))
    }
}

/// Captures window stills and keeps a bounded cache of images for live Accessibility identities.
@MainActor
final class WindowCapture {
    private enum CaptureFailure: Error {
        case invalidSize
        case blankImage
    }

    private static let imageBudget = 96 * 1_024 * 1_024
    private let lastImages = NSCache<NSUUID, WindowStill>()
    private var knownWindows: [WindowOwner: Set<UUID>] = [:]

    init() {
        lastImages.totalCostLimit = Self.imageBudget
    }

    /// Removes frames for apps that quit and clears saved pixels when recording access is unavailable.
    func retain(owners: Set<WindowOwner>, canCapture: Bool) {
        if !canCapture {
            lastImages.removeAllObjects()
            knownWindows.removeAll()
        } else {
            let terminatedOwners = Set(knownWindows.keys).subtracting(owners)
            for owner in terminatedOwners {
                removeImages(for: knownWindows.removeValue(forKey: owner) ?? [])
            }
        }
    }

    /// Captures stills by unambiguous identity and preserves selectable tiles when capture fails.
    func previews(for windows: [ApplicationWindow], owners: [WindowOwner], canCapture: Bool) async -> [WindowPreview] {
        guard !Task.isCancelled else { return [] }
        guard canCapture else {
            return windows.map { WindowPreview(window: $0, picture: .unavailable("Screen Recording is off")) }
        }
        let byOwner = Dictionary(grouping: windows, by: \.owner)
        for owner in owners {
            let liveIDs = Set((byOwner[owner] ?? []).map(\.id))
            removeImages(for: knownWindows[owner, default: []].subtracting(liveIDs))
            knownWindows[owner] = liveIDs
        }
        guard !windows.isEmpty else { return [] }

        let sources: [SCWindow]
        do {
            let shareable = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            guard !Task.isCancelled else { return [] }
            let processes = Set(owners.map(\.processID))
            sources = shareable.windows.filter { window in
                window.owningApplication.map { processes.contains($0.processID) } == true
            }
        } catch {
            return windows.map { WindowPreview(window: $0, picture: fallback(for: $0, reason: "Capture list unavailable")) }
        }

        let candidates = sources.compactMap { source -> CaptureWindow? in
            guard let processID = source.owningApplication?.processID else { return nil }
            let title = source.title?.trimmingCharacters(in: .controlCharacters)
            return CaptureWindow(
                id: source.windowID,
                processID: processID,
                title: title?.isEmpty == false ? title : nil,
                frame: source.frame
            )
        }
        let pairs = WindowMatching.match(windows, to: candidates)
        let sourceByID = Dictionary(sources.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })
        var previews: [WindowPreview] = []
        for window in windows {
            guard !Task.isCancelled else { return [] }
            let picture: PreviewImage
            let captureNumber = pairs[window.id]
            if let captureNumber, let source = sourceByID[captureNumber] {
                picture = await thumbnail(source, for: window)
            } else {
                picture = fallback(for: window, reason: "Image unavailable")
            }
            previews.append(WindowPreview(window: window, picture: picture, captureNumber: captureNumber))
        }
        return previews
    }

    /// Recaptures only the hovered window at full resolution, using the identity resolved for its tile.
    func fullSize(for preview: WindowPreview) async -> WindowStill? {
        guard let number = preview.captureNumber, CGPreflightScreenCaptureAccess(), !Task.isCancelled else { return nil }
        do {
            let shareable = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
            try Task.checkCancellation()
            let sources = shareable.windows.filter {
                $0.windowID == number && $0.owningApplication?.processID == preview.window.owner.processID
            }
            guard sources.count == 1, let source = sources.first else { return nil }
            let still = try await capture(source, for: preview.window, detail: .fullSize)
            remember(still, for: preview.window.id)
            return still
        } catch {
            return nil
        }
    }

    private func thumbnail(_ source: SCWindow, for window: ApplicationWindow) async -> PreviewImage {
        do {
            let still = try await capture(source, for: window, detail: .thumbnail)
            remember(still, for: window.id)
            return .captured(still)
        } catch CaptureFailure.blankImage {
            return fallback(for: window, reason: "Capture returned a blank image")
        } catch {
            return fallback(for: window, reason: "Capture returned no image")
        }
    }

    private func capture(_ source: SCWindow, for window: ApplicationWindow,
                         detail: CaptureDimensions.Detail) async throws -> WindowStill {
        let filter = SCContentFilter(desktopIndependentWindow: source)
        let bounds = source.frame
        guard let dimensions = CaptureDimensions.forWindow(bounds.size, pixelScale: CGFloat(filter.pointPixelScale), detail: detail)
        else { throw CaptureFailure.invalidSize }
        let configuration = SCStreamConfiguration()
        configuration.width = dimensions.width
        configuration.height = dimensions.height
        configuration.captureResolution = .best
        configuration.ignoreShadowsSingleWindow = true
        configuration.showsCursor = false

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        try Task.checkCancellation()
        guard PreviewPixels.containsDetail(in: image) else { throw CaptureFailure.blankImage }
        return WindowStill(image: image, frame: window.frame ?? bounds)
    }

    private func remember(_ still: WindowStill, for id: UUID) {
        lastImages.setObject(still, forKey: id as NSUUID, cost: still.image.bytesPerRow * still.image.height)
    }

    private func fallback(for window: ApplicationWindow, reason: String) -> PreviewImage {
        .whenUnavailable(for: window, saved: lastImages.object(forKey: window.id as NSUUID), reason: reason)
    }

    private func removeImages(for ids: Set<UUID>) {
        for id in ids { lastImages.removeObject(forKey: id as NSUUID) }
    }
}

/// Screens out empty or solid-color surfaces returned as unavailable previews.
enum PreviewPixels {
    private static let sampleSide = 12
    private static let bytesPerPixel = 4

    /// Looks for pixel variation in a small RGBA downsample of the captured still.
    static func containsDetail(in image: CGImage) -> Bool {
        let side = sampleSide
        guard let sample = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * bytesPerPixel,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let data = sample.data else { return false }

        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        sample.clear(bounds)
        sample.draw(image, in: bounds)
        let pixels = data.assumingMemoryBound(to: UInt32.self)
        return UnsafeBufferPointer(start: pixels, count: side * side).contains { $0 != pixels[0] }
    }
}
