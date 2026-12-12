import CoreGraphics

/// Fits up to five previews in each row and keeps additional rows reachable by scrolling.
struct PreviewGridLayout {
    static let inset: CGFloat = 12
    static let headerHeight: CGFloat = 21
    static let spacing: CGFloat = 8
    private static let maximumColumns = 5
    private static let preferredPreviewWidth: CGFloat = 301.5
    private static let minimumPreviewWidth: CGFloat = 128
    private static let pictureHeightRatio: CGFloat = 0.52
    private static let labelsHeight: CGFloat = 56

    let columns: Int
    let rowCount: Int
    let tileSize: CGSize
    let contentSize: CGSize
    let viewportHeight: CGFloat
    let panelSize: CGSize

    init(windowCount: Int, available: CGSize) {
        let availableWidth = max(1, available.width - 2 * Self.inset)
        let fittingColumns = Int((availableWidth + Self.spacing) / (Self.minimumPreviewWidth + Self.spacing))
        columns = max(1, min(Self.maximumColumns, windowCount, fittingColumns))
        rowCount = max(0, (windowCount + columns - 1) / columns)
        let columnGaps = CGFloat(columns - 1) * Self.spacing
        let tileWidth = min(Self.preferredPreviewWidth, (availableWidth - columnGaps) / CGFloat(columns))
        tileSize = CGSize(width: tileWidth, height: (tileWidth * Self.pictureHeightRatio).rounded() + Self.labelsHeight)
        let rowsHeight = CGFloat(rowCount) * tileSize.height + CGFloat(max(0, rowCount - 1)) * Self.spacing
        contentSize = CGSize(width: CGFloat(columns) * tileWidth + columnGaps, height: rowsHeight)
        let headerSpace = Self.headerHeight + Self.spacing + 2 * Self.inset
        viewportHeight = min(rowsHeight, max(1, available.height - headerSpace))
        panelSize = CGSize(width: contentSize.width + 2 * Self.inset, height: viewportHeight + headerSpace)
    }

    /// Places items in row-major order, starting at the top of the scroll document.
    func tileFrame(at index: Int) -> CGRect {
        let row = index / columns
        let column = index % columns
        return CGRect(
            x: CGFloat(column) * (tileSize.width + Self.spacing),
            y: contentSize.height - tileSize.height - CGFloat(row) * (tileSize.height + Self.spacing),
            width: tileSize.width,
            height: tileSize.height
        )
    }
}
