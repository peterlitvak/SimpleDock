import CoreGraphics
import Testing

@testable import SimpleDock

/// Checks Dock placement and the pointer path into the strip for supported edges.
struct DockGeometryTests {
    private let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)
    private let panelSize = CGSize(width: 460, height: 200)

    @Test func bottomStripStaysOnScreenAndTheApproachExcludesAdjacentIcons() {
        let visible = CGRect(x: 0, y: 70, width: 1200, height: 700)
        let icon = CGRect(x: 40, y: 8, width: 60, height: 62)
        let geometry = DockGeometry(icon: icon, screen: screen, visibleScreen: visible)
        let panel = geometry.panelFrame(size: panelSize)

        #expect(visible.contains(panel))
        #expect(panel.minY > icon.maxY)
        #expect(geometry.bridges(CGPoint(x: icon.midX, y: (icon.maxY + panel.minY) / 2), to: panel))
        #expect(!geometry.bridges(CGPoint(x: panel.maxX, y: icon.maxY + 1), to: panel))
        #expect(!geometry.bridges(CGPoint(x: icon.midX + 90, y: icon.midY), to: panel))
    }

    @Test func verticalDocksPlaceTheStripOnTheirDesktopSide() {
        let leftScreen = CGRect(x: 72, y: 0, width: 1128, height: 770)
        let leftIcon = CGRect(x: 8, y: 380, width: 64, height: 60)
        let left = DockGeometry(icon: leftIcon, screen: screen, visibleScreen: leftScreen)
        let leftPanel = left.panelFrame(size: panelSize)
        #expect(leftPanel.minX > leftIcon.maxX)
        #expect(left.bridges(CGPoint(x: (leftPanel.minX + leftIcon.maxX) / 2, y: leftIcon.midY), to: leftPanel))

        let rightScreen = CGRect(x: 0, y: 0, width: 1128, height: 770)
        let rightIcon = CGRect(x: 1128, y: 380, width: 64, height: 60)
        let right = DockGeometry(icon: rightIcon, screen: screen, visibleScreen: rightScreen)
        let rightPanel = right.panelFrame(size: panelSize)
        #expect(rightPanel.maxX < rightIcon.minX)
        #expect(right.bridges(CGPoint(x: (rightPanel.maxX + rightIcon.minX) / 2, y: rightIcon.midY), to: rightPanel))
    }

    @Test func hiddenDockOnAnotherDisplayCanUseTheNearestEdge() {
        let display = CGRect(x: -1600, y: 150, width: 1600, height: 900)
        let icon = CGRect(x: -1598, y: 610, width: 75, height: 60)
        let geometry = DockGeometry(icon: icon, screen: display, visibleScreen: display)
        let panel = geometry.panelFrame(size: panelSize)

        #expect(panel.minX > icon.maxX)
        #expect(display.contains(panel))
        #expect(DockGeometry.isNearDock(CGPoint(x: icon.midX, y: icon.midY), screen: display, visible: display))
    }
}
