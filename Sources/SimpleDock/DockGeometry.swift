import CoreGraphics

/// Positions the strip inside the visible screen and tracks the gap back to its Dock icon.
struct DockGeometry {
    enum Edge {
        case bottom, left, right
    }

    private static let displayMargin: CGFloat = 6
    private static let iconGap: CGFloat = 8
    private static let approachMargin: CGFloat = 10
    private static let dockHitBand: CGFloat = 192

    let icon: CGRect
    let visibleScreen: CGRect
    let edge: Edge

    init(icon: CGRect, screen: CGRect, visibleScreen: CGRect) {
        self.icon = icon
        self.visibleScreen = visibleScreen
        edge = Self.reservedEdge(screen: screen, visible: visibleScreen) ?? Self.nearestEdge(to: icon, on: screen)
    }

    var availableSize: CGSize {
        let width = visibleScreen.width - 2 * Self.displayMargin
        let height = visibleScreen.height - 2 * Self.displayMargin
        return switch edge {
        case .bottom:
            CGSize(width: width, height: min(height, visibleScreen.maxY - icon.maxY - Self.iconGap - Self.displayMargin))
        case .left:
            CGSize(width: min(width, visibleScreen.maxX - icon.maxX - Self.iconGap - Self.displayMargin), height: height)
        case .right:
            CGSize(width: min(width, icon.minX - visibleScreen.minX - Self.iconGap - Self.displayMargin), height: height)
        }
    }

    /// Limits Accessibility hit tests to the Dock edge, including its magnified icons.
    static func isNearDock(_ point: CGPoint, screen: CGRect, visible: CGRect) -> Bool {
        let bottom = point.y <= max(screen.minY + dockHitBand, visible.minY)
        let left = point.x <= max(screen.minX + dockHitBand, visible.minX)
        let right = point.x >= min(screen.maxX - dockHitBand, visible.maxX)
        return switch reservedEdge(screen: screen, visible: visible) {
        case .bottom: bottom
        case .left: left
        case .right: right
        case nil: bottom || left || right
        }
    }

    /// Anchors the panel beside the Dock, flipping inward for a vertical Dock.
    func panelFrame(size: CGSize) -> CGRect {
        let safe = visibleScreen.insetBy(dx: Self.displayMargin, dy: Self.displayMargin)
        let preferred: CGPoint = switch edge {
        case .bottom: CGPoint(x: icon.midX - size.width / 2, y: icon.maxY + Self.iconGap)
        case .left: CGPoint(x: icon.maxX + Self.iconGap, y: icon.midY - size.height / 2)
        case .right: CGPoint(x: icon.minX - size.width - Self.iconGap, y: icon.midY - size.height / 2)
        }
        return CGRect(
            x: max(safe.minX, min(preferred.x, safe.maxX - size.width)),
            y: max(safe.minY, min(preferred.y, safe.maxY - size.height)),
            width: size.width,
            height: size.height
        )
    }

    /// A narrow path fans out from the icon toward the closest edge of the strip.
    func bridges(_ point: CGPoint, to panel: CGRect) -> Bool {
        switch edge {
        case .bottom:
            between(point.y - icon.maxY, span: panel.minY - icon.maxY, across: point.x,
                    near: icon.minX...icon.maxX, far: panel.minX...panel.maxX)
        case .left:
            between(point.x - icon.maxX, span: panel.minX - icon.maxX, across: point.y,
                    near: icon.minY...icon.maxY, far: panel.minY...panel.maxY)
        case .right:
            between(icon.minX - point.x, span: icon.minX - panel.maxX, across: point.y,
                    near: icon.minY...icon.maxY, far: panel.minY...panel.maxY)
        }
    }

    private func between(_ offset: CGFloat, span: CGFloat, across: CGFloat,
                         near: ClosedRange<CGFloat>, far: ClosedRange<CGFloat>) -> Bool {
        guard span > 0, offset >= 0, offset <= span else { return false }
        let fraction = offset / span
        let lower = near.lowerBound + fraction * (far.lowerBound - near.lowerBound)
        let upper = near.upperBound + fraction * (far.upperBound - near.upperBound)
        return (lower - Self.approachMargin...upper + Self.approachMargin).contains(across)
    }

    private static func reservedEdge(screen: CGRect, visible: CGRect) -> Edge? {
        let left = visible.minX - screen.minX
        let right = screen.maxX - visible.maxX
        let bottom = visible.minY - screen.minY
        if max(left, right, bottom) < approachMargin { return nil }
        if bottom >= max(left, right) { return .bottom }
        return left > right ? .left : .right
    }

    private static func nearestEdge(to icon: CGRect, on screen: CGRect) -> Edge {
        let left = abs(icon.minX - screen.minX)
        let right = abs(screen.maxX - icon.maxX)
        let bottom = abs(icon.minY - screen.minY)
        if bottom <= min(left, right) { return .bottom }
        return left < right ? .left : .right
    }
}
