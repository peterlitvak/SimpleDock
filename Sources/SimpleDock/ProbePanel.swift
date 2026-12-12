import AppKit

/// A panel that can display controls without taking keyboard focus from the active app.
@MainActor
private final class PreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Draws captured pixels with high-quality interpolation when the output size differs.
@MainActor
private final class PreviewImageView: NSImageView {
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current?.imageInterpolation = .high
        super.draw(dirtyRect)
    }
}

/// A selectable tile that reports hover while the preview strip is inactive.
@MainActor
private final class PreviewTile: NSButton {
    private static let imageInset: CGFloat = 8
    private let thumbnail = PreviewImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")

    let windowID: UUID
    var onHover: ((UUID, Bool) -> Void)?
    private var hoverArea: NSTrackingArea?

    init(windowID: UUID) {
        self.windowID = windowID
        super.init(frame: .zero)
        setButtonType(.momentaryChange)
        isBordered = false
        title = ""
        wantsLayer = true
        layer?.cornerRadius = 11
        highlightTile(false)
        thumbnail.imageScaling = .scaleProportionallyDown
        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        stateLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        stateLabel.textColor = .secondaryLabelColor
        for label in [titleLabel, stateLabel] { label.lineBreakMode = .byTruncatingTail }
        for view in [thumbnail, titleLabel, stateLabel] { addSubview(view) }
        setAccessibilityIdentifier(windowID.uuidString)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Updates the image and metadata without replacing the button's hover tracking area.
    func present(_ preview: WindowPreview) {
        thumbnail.image = preview.picture.still.map { NSImage(cgImage: $0.image, size: $0.frame.size) }
            ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        let rawTitle = preview.window.title ?? "Untitled window"
        let name = rawTitle.hasPrefix("/") ? (rawTitle as NSString).lastPathComponent : rawTitle
        titleLabel.stringValue = name
        let windowState = switch (preview.window.isMinimized, preview.window.isHidden) {
        case (true?, true): "Minimized · Hidden"
        case (true?, false): "Minimized"
        case (_, true): "Hidden"
        case (false?, false): preview.window.isFrontWindow ? "Front window" : ""
        case (nil, false): ""
        }
        let spaceState = preview.window.space.flatMap { $0.isCurrent ? nil : "Space \($0.number)" }
        let state = [spaceState, windowState].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let caption = switch preview.picture {
        case .captured: state
        default: [state, preview.picture.status].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        stateLabel.stringValue = caption
        let detail = preview.frame.map { "\(Int($0.width)) × \(Int($0.height))" }
        let accessibilityState = state.isEmpty ? "Open" : state
        setAccessibilityLabel(([name, accessibilityState] + [detail, preview.picture.status].compactMap { $0 }).joined(separator: ", "))
        toolTip = [name, caption, detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    override func layout() {
        super.layout()
        let inset = Self.imageInset
        let textWidth = max(0, bounds.width - 2 * inset)
        let thumbnailHeight = max(0, bounds.height - 52)
        thumbnail.frame = CGRect(x: inset, y: isFlipped ? 8 : 44, width: textWidth, height: thumbnailHeight)
        titleLabel.frame = CGRect(x: inset, y: isFlipped ? bounds.height - 41 : 24, width: textWidth, height: 17)
        stateLabel.frame = CGRect(x: inset, y: isFlipped ? bounds.height - 21 : 7, width: textWidth, height: 14)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        highlightTile(true)
        onHover?(windowID, true)
    }

    override func mouseExited(with event: NSEvent) {
        highlightTile(false)
        onHover?(windowID, false)
    }

    private func highlightTile(_ highlighted: Bool) {
        layer?.backgroundColor = highlighted
            ? NSColor.selectedContentBackgroundColor.withAlphaComponent(0.23).cgColor
            : NSColor.controlBackgroundColor.withAlphaComponent(0.65).cgColor
    }
}

/// Shows one hovered app's windows in an anchored, scrollable strip.
@MainActor
final class ProbePanel: NSObject {
    private let window = PreviewPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let appNameLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let document = NSView()
    private var tiles: [UUID: PreviewTile] = [:]
    private var tileOrder: [UUID] = []

    var onSelect: ((UUID) -> Void)?
    var onHover: ((UUID, Bool) -> Void)?

    var windowNumber: Int { window.windowNumber }
    var visibleFrame: CGRect? { window.isVisible ? window.frame : nil }

    /// Resolves the tile at a screen point against the current scroll viewport.
    func tileID(at point: CGPoint) -> UUID? {
        guard visibleFrame?.contains(point) == true else { return nil }
        let local = window.convertPoint(fromScreen: point)
        let documentPoint = document.convert(local, from: nil)
        guard document.visibleRect.contains(documentPoint) else { return nil }
        return tileOrder.first { tiles[$0]?.frame.contains(documentPoint) == true }
    }

    override init() {
        super.init()
        window.level = .floating
        window.animationBehavior = .none
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true

        let background = NSVisualEffectView()
        background.material = .popover
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 16
        background.layer?.masksToBounds = true
        window.contentView = background

        appNameLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        appNameLabel.lineBreakMode = .byTruncatingTail
        scrollView.drawsBackground = false
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.documentView = document
        background.addSubview(appNameLabel)
        background.addSubview(scrollView)
    }

    /// Displays the supplied inventory and reuses buttons whose underlying window identities remain.
    func show(appName: String, previews: [WindowPreview], geometry: DockGeometry) {
        let order = previews.map(\.window.id)
        let oldHeight = document.frame.height
        for (id, tile) in tiles where !order.contains(id) { tile.removeFromSuperview() }
        tiles = tiles.filter { order.contains($0.key) }
        for preview in previews {
            let id = preview.window.id
            let tile: PreviewTile
            if let existing = tiles[id] {
                tile = existing
            } else {
                tile = PreviewTile(windowID: id)
                tile.target = self
                tile.action = #selector(select(_:))
                tile.onHover = { [weak self] id, entered in self?.onHover?(id, entered) }
                document.addSubview(tile)
                tiles[id] = tile
            }
            tile.present(preview)
        }
        tileOrder = order
        appNameLabel.stringValue = appName
        window.title = "\(appName) Window Previews"
        place(geometry, firstLayout: oldHeight == 0)
        window.orderFrontRegardless()
    }

    /// Repositions the panel as a magnified icon's frame changes.
    func reposition(_ geometry: DockGeometry) {
        if window.isVisible { place(geometry, firstLayout: false) }
    }

    func dismiss() {
        window.orderOut(nil)
        for tile in tiles.values { tile.removeFromSuperview() }
        tiles.removeAll()
        tileOrder.removeAll()
        document.frame.size = .zero
    }

    private func place(_ geometry: DockGeometry, firstLayout: Bool) {
        let layout = PreviewGridLayout(windowCount: tileOrder.count, available: geometry.availableSize)
        let oldOffset = max(0, document.frame.height - scrollView.contentView.bounds.maxY)
        let targetFrame = geometry.panelFrame(size: layout.panelSize)
        if window.frame != targetFrame {
            window.setFrame(targetFrame, display: true)
        }

        let inset = PreviewGridLayout.inset
        appNameLabel.frame = CGRect(
            x: inset + 2, y: layout.panelSize.height - inset - PreviewGridLayout.headerHeight,
            width: layout.contentSize.width, height: PreviewGridLayout.headerHeight
        )
        let scrollFrame = CGRect(x: inset, y: inset, width: layout.contentSize.width, height: layout.viewportHeight)
        if scrollView.frame != scrollFrame || document.frame.size != layout.contentSize {
            scrollView.frame = scrollFrame
            document.frame.size = layout.contentSize
            scrollView.hasVerticalScroller = layout.contentSize.height > layout.viewportHeight
            let origin = max(0, layout.contentSize.height - scrollView.contentSize.height - (firstLayout ? 0 : oldOffset))
            scrollView.contentView.scroll(to: CGPoint(x: 0, y: origin))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        for (index, id) in tileOrder.enumerated() {
            let frame = layout.tileFrame(at: index)
            if let tile = tiles[id], tile.frame != frame { tile.frame = frame }
        }
    }

    @objc private func select(_ tile: PreviewTile) { onSelect?(tile.windowID) }
}

/// Displays one still under the strip at the real window's original desktop bounds.
@MainActor
final class FullSizePreview {
    private let window = PreviewPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private let imageView = PreviewImageView()

    /// Composites the large preview over the desktop at the selected opacity.
    var opacity: CGFloat {
        get { window.alphaValue }
        set { window.alphaValue = newValue }
    }

    init(opacity: CGFloat) {
        imageView.imageScaling = .scaleAxesIndependently
        window.contentView = imageView
        window.level = .floating
        window.animationBehavior = .none
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.alphaValue = opacity
    }

    /// Converts top-left global Accessibility coordinates to AppKit window coordinates.
    func show(image: CGImage, at frame: CGRect, below strip: Int) {
        guard let primaryScreen = NSScreen.screens.first else { return }
        imageView.image = NSImage(cgImage: image, size: frame.size)
        let origin = CGPoint(x: frame.minX, y: primaryScreen.frame.maxY - frame.maxY)
        window.setFrame(CGRect(origin: origin, size: frame.size), display: true)
        window.order(.below, relativeTo: strip)
    }

    func dismiss() {
        window.orderOut(nil)
        imageView.image = nil
    }
}
