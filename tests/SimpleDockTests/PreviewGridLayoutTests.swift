import CoreGraphics
import Testing

@testable import SimpleDock

/// Covers the configured preview size, row wrapping, and overflow on smaller screens.
struct PreviewGridLayoutTests {
    @Test func sixthWindowBeginsASecondRow() {
        let layout = PreviewGridLayout(windowCount: 6, available: CGSize(width: 1700, height: 620))

        #expect(layout.columns == 5)
        #expect(layout.rowCount == 2)
        #expect(layout.tileSize.width == 301.5)
        #expect(layout.tileFrame(at: 0).minY == layout.tileFrame(at: 4).minY)
        #expect(layout.tileFrame(at: 5).minX == layout.tileFrame(at: 0).minX)
        #expect(layout.tileFrame(at: 5).maxY < layout.tileFrame(at: 0).minY)
    }

    @Test func tallInventoriesAreScrollableAndStayWithinTheAvailableScreen() {
        let available = CGSize(width: 700, height: 300)
        let layout = PreviewGridLayout(windowCount: 16, available: available)

        #expect(layout.panelSize.width <= available.width)
        #expect(layout.panelSize.height <= available.height)
        #expect(layout.viewportHeight < layout.contentSize.height)
        #expect(layout.tileFrame(at: 15).minY == 0)
    }
}
