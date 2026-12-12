import AppKit
@preconcurrency import ApplicationServices
import CoreGraphics
import ServiceManagement

/// Owns an app-specific hover session from the Dock icon through the preview and selection.
@MainActor
private final class ProbeController: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private struct Session {
        let id = UUID()
        let bundlePath: String
        let apps: [NSRunningApplication]
        let owners: [WindowOwner]
        let name: String
        var geometry: DockGeometry
    }

    private struct TileHover {
        let id: UUID
        let deadline: ContinuousClock.Instant
    }

    private enum OverlayEvent: Sendable {
        case deadline
        case fullSize(WindowStill?)
    }

    private static let dockBundleID = "com.apple.dock"
    private static let pointerFallbackInterval: TimeInterval = 0.12
    private static let pointerTolerance: CGFloat = 4
    private static let inventoryInterval = Duration.milliseconds(550)
    private static let firstPreviewDelay = Duration.milliseconds(500)
    private static let followingPreviewDelay = Duration.milliseconds(200)
    private static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "SimpleDock"

    private let dock: DockAccessibility
    private let accessibility: WindowAccessibility
    private let capture: WindowCapture
    private let spaces: WindowSpaces
    private let missionControl: MissionControl
    private let panel: ProbePanel
    private let overlay: FullSizePreview
    private let previewOpacity: PreviewOpacity
    private let permissions: NativePermissionRequests
    private let loginLaunch: LoginLaunch
    private let clock = ContinuousClock()
    private var mouseMonitor: Any?
    private var pointerTimer: Timer?
    private var statusItem: NSStatusItem?
    private var observations: [(NotificationCenter, NSObjectProtocol)] = []
    private var hitTest: Task<Void, Never>?
    private var hitGeneration = UUID()
    private var inventoryTask: Task<Void, Never>?
    private var overlayTask: Task<Void, Never>?
    private var session: Session?
    private var previews: [WindowPreview] = []
    private var tileHover: TileHover?
    private var presentedOverlay: UUID?
    private var hasShownOverlay = false
    private var isSelecting = false
    private var isSleeping = false
    private var permissionTask: Task<Void, Never>?

    init(
        dock: DockAccessibility, accessibility: WindowAccessibility,
        capture: WindowCapture, spaces: WindowSpaces, missionControl: MissionControl,
        panel: ProbePanel, overlay: FullSizePreview, previewOpacity: PreviewOpacity,
        permissions: NativePermissionRequests, loginLaunch: LoginLaunch
    ) {
        self.dock = dock
        self.accessibility = accessibility
        self.capture = capture
        self.spaces = spaces
        self.missionControl = missionControl
        self.panel = panel
        self.overlay = overlay
        self.previewOpacity = previewOpacity
        self.permissions = permissions
        self.loginLaunch = loginLaunch
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel.onHover = { [weak self] id, entered in self?.hover(windowID: id, entered: entered) }
        panel.onSelect = { [weak self] id in self?.select(windowID: id) }
        configureLoginLaunchDefault()
        addStatusItem()
        registerEnvironmentChanges()
        if Bundle.main.bundleURL.pathExtension == "app" {
            permissionTask = Task { [permissions] in
                while !Task.isCancelled && !permissions.requestMissingAtStartup() {
                    do { try await Task.sleep(for: .seconds(1)) }
                    catch { return }
                }
            }
        }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            Task { @MainActor in self?.samplePointer() }
        }
        // Stationary pointers need another read when the Dock reveals or magnifies an icon.
        let timer = Timer(timeInterval: Self.pointerFallbackInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.samplePointer() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
        samplePointer()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        pointerTimer?.invalidate()
        permissionTask?.cancel()
        hitTest?.cancel()
        endSession()
        for (center, observer) in observations { center.removeObserver(observer) }
    }

    private func addStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: Self.appName)
        item.button?.toolTip = Self.appName
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        menuNeedsUpdate(menu)
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if AXIsProcessTrusted() {
            addMenuItem("Accessibility Allowed", to: menu)
        } else {
            addMenuItem("Allow Accessibility…", action: #selector(requestAccessibility), to: menu)
        }
        if CGPreflightScreenCaptureAccess() {
            addMenuItem("Screen Recording Allowed", to: menu)
        } else {
            addMenuItem("Allow Screen Recording…", action: #selector(requestScreenRecording), to: menu)
        }
        menu.addItem(.separator())
        let opacityItem = NSMenuItem(title: PreviewOpacityMenuView.label, action: nil, keyEquivalent: "")
        opacityItem.view = PreviewOpacityMenuView(opacity: previewOpacity) { [weak overlay] alpha in
            overlay?.opacity = alpha
        }
        menu.addItem(opacityItem)
        menu.addItem(.separator())
        switch loginLaunch.state {
        case .off:
            addMenuItem("Launch at Login", action: #selector(enableLoginLaunch), to: menu)
        case .on:
            addMenuItem("Launch at Login", action: #selector(disableLoginLaunch), to: menu).state = .on
        case .needsApproval:
            addMenuItem("Launch at Login Needs Approval…", action: #selector(reviewLoginLaunch), to: menu).state = .mixed
            addMenuItem("Cancel Login Launch", action: #selector(disableLoginLaunch), to: menu)
        case .unavailable:
            addMenuItem("Launch at Login Unavailable", to: menu)
        }
        menu.addItem(.separator())
        addMenuItem("About \(Self.appName)", action: #selector(showAbout), to: menu)
        addMenuItem("Quit \(Self.appName)", action: #selector(quit), to: menu)
    }

    @discardableResult
    private func addMenuItem(_ title: String, action: Selector? = nil, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = action != nil
        menu.addItem(item)
        return item
    }

    @objc private func requestAccessibility() { permissions.requestAccessibility() }

    @objc private func requestScreenRecording() { permissions.requestScreenRecording() }

    @objc private func enableLoginLaunch() { setLoginLaunch(enabled: true) }

    @objc private func disableLoginLaunch() { setLoginLaunch(enabled: false) }

    @objc private func reviewLoginLaunch() { loginLaunch.reviewInSystemSettings() }

    /// Applies the login default to release copies in the system or user's Applications folder.
    private func configureLoginLaunchDefault() {
        let bundle = Bundle.main
        guard let identifier = bundle.bundleIdentifier, !identifier.hasSuffix(".dev") else { return }
        let directory = bundle.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
        let applicationFolders = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        guard applicationFolders.contains(where: { $0.resolvingSymlinksInPath().standardizedFileURL.path == directory }) else { return }

        do {
            try loginLaunch.applyDefaultIfNeeded()
        } catch {
            let diagnostic = error as NSError
            NSLog("Could not set the Launch at Login default (%@ %ld).", diagnostic.domain, diagnostic.code)
        }
    }

    private func setLoginLaunch(enabled: Bool) {
        do {
            try loginLaunch.setEnabled(enabled)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t change Launch at Login"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            NSApplication.shared.activate()
            alert.runModal()
        }
    }

    /// Opens the native About panel with the project's credits.
    @objc private func showAbout() {
        let app = NSApplication.shared
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let credits = NSAttributedString(
            string: "Product and design idea by Peter Litvak\nImplementation by Codex",
            attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph,
            ]
        )
        app.activate()
        app.orderFrontStandardAboutPanel(options: [.applicationName: Self.appName, .credits: credits])
    }

    @objc private func quit() { NSApplication.shared.terminate(nil) }

    private func registerEnvironmentChanges() {
        let workspace = NSWorkspace.shared.notificationCenter
        observe(NSWorkspace.willSleepNotification, at: workspace) { [weak self] _ in
            self?.isSleeping = true
            self?.resetHoverContext()
        }
        observe(NSWorkspace.didWakeNotification, at: workspace) { [weak self] _ in
            self?.isSleeping = false
            self?.resetHoverContext()
        }
        observe(NSWorkspace.activeSpaceDidChangeNotification, at: workspace) { [weak self] _ in
            self?.resetHoverContext()
        }
        observe(NSApplication.didChangeScreenParametersNotification, at: .default) { [weak self] _ in
            self?.resetHoverContext()
        }
        for event in [NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didLaunchApplicationNotification] {
            observe(event, at: workspace) { [weak self] launchedOrTerminated in
                guard let self, let app = launchedOrTerminated else { return }
                if app.bundleIdentifier == Self.dockBundleID || session.map({ $0.bundlePath == Self.bundlePath(of: app) }) == true {
                    resetHoverContext()
                }
            }
        }
    }

    private func observe(_ event: Notification.Name, at center: NotificationCenter,
                         handle: @escaping @MainActor (NSRunningApplication?) -> Void) {
        let token = center.addObserver(forName: event, object: nil, queue: .main) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { handle(app) }
        }
        observations.append((center, token))
    }

    /// Drops stale Dock lookups and panels after the desktop or Dock changes.
    private func resetHoverContext() {
        hitGeneration = UUID()
        hitTest?.cancel()
        hitTest = nil
        endSession()
        samplePointer()
    }

    /// Samples the current pointer and asks Accessibility only near a possible Dock edge.
    private func samplePointer() {
        guard !isSelecting, !isSleeping else { return }
        let pointer = NSEvent.mouseLocation
        if panel.visibleFrame?.contains(pointer) == true {
            if let id = panel.tileID(at: pointer) {
                hover(windowID: id, entered: true)
            } else if tileHover != nil {
                clearTileHover()
            }
            return
        }
        guard let screen = screen(at: pointer),
              DockGeometry.isNearDock(pointer, screen: screen.frame, visible: screen.visibleFrame) else {
            if !isBetweenIconAndPanel(pointer) { endSession() }
            return
        }
        if let session, !session.geometry.icon.contains(pointer), !isBetweenIconAndPanel(pointer) {
            endSession()
        }
        guard hitTest == nil, NSEvent.pressedMouseButtons == 0, AXIsProcessTrusted(),
              let primaryTop = NSScreen.screens.first?.frame.maxY,
              let runningDock = NSRunningApplication.runningApplications(withBundleIdentifier: Self.dockBundleID).first else { return }

        let quartzPoint = CGPoint(x: pointer.x, y: primaryTop - pointer.y)
        let dockPID = runningDock.processIdentifier
        let generation = hitGeneration
        hitTest = Task { [weak self] in
            guard let self else { return }
            let icon = await dock.icon(at: quartzPoint, dockProcessID: dockPID)
            guard !Task.isCancelled, hitGeneration == generation else { return }
            let running = icon == nil ? [] : NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && !$0.isTerminated
            }
            var matching = running.filter { Self.bundlePath(of: $0) == icon?.bundlePath }
            if let icon, matching.count > 1 {
                let position = await dock.position(of: icon, at: quartzPoint, dockProcessID: dockPID)
                matching = position?.instances(from: matching) ?? []
            }
            guard !Task.isCancelled, hitGeneration == generation else { return }
            hitTest = nil
            guard !isSelecting else { return }
            let currentPointer = NSEvent.mouseLocation
            guard abs(currentPointer.x - pointer.x) <= Self.pointerTolerance,
                  abs(currentPointer.y - pointer.y) <= Self.pointerTolerance else {
                samplePointer()
                return
            }
            handleHit(icon, matching: matching, running: running, at: currentPointer, primaryTop: primaryTop)
        }
    }

    private func handleHit(_ icon: DockIcon?, matching: [NSRunningApplication], running: [NSRunningApplication],
                           at pointer: CGPoint, primaryTop: CGFloat) {
        if panel.visibleFrame?.contains(pointer) == true { return }
        guard let icon else {
            if !isBetweenIconAndPanel(pointer) { endSession() }
            return
        }
        let bounds = CGRect(x: icon.frame.minX, y: primaryTop - icon.frame.maxY,
                            width: icon.frame.width, height: icon.frame.height)
        guard bounds.contains(pointer), let screen = screen(at: pointer) else {
            if !isBetweenIconAndPanel(pointer) { endSession() }
            return
        }
        let geometry = DockGeometry(icon: bounds, screen: screen.frame, visibleScreen: screen.visibleFrame)
        let owners = matching.map(Self.owner(of:))
        if let current = session, current.bundlePath == icon.bundlePath, current.owners == owners {
            if current.geometry.icon != bounds || current.geometry.visibleScreen != geometry.visibleScreen {
                session?.geometry = geometry
                panel.reposition(geometry)
            }
            return
        }
        endSession()

        guard let app = matching.first else { return }
        let active = Session(
            bundlePath: icon.bundlePath, apps: matching, owners: owners,
            name: app.localizedName ?? URL(fileURLWithPath: icon.bundlePath).deletingPathExtension().lastPathComponent,
            geometry: geometry
        )
        session = active
        let liveOwners = Set(running.map(Self.owner(of:)))
        inventoryTask = Task { [weak self] in
            await self?.watchWindows(for: active, liveOwners: liveOwners)
        }
    }

    private static func owner(of app: NSRunningApplication) -> WindowOwner {
        WindowOwner(processID: app.processIdentifier, launchDate: app.launchDate)
    }

    private static func bundlePath(of app: NSRunningApplication) -> String? {
        app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func screen(at point: CGPoint) -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(point) }
    }

    private func isBetweenIconAndPanel(_ point: CGPoint) -> Bool {
        guard let session, let frame = panel.visibleFrame else { return false }
        return session.geometry.bridges(point, to: frame)
    }

    /// Publishes the window list first, then its images, while this icon remains the active target.
    private func watchWindows(for target: Session, liveOwners: Set<WindowOwner>) async {
        await accessibility.retain(owners: liveOwners)
        var previousWindows: [ApplicationWindow]?
        var previousPermission: Bool?
        while !Task.isCancelled, session?.id == target.id, target.apps.contains(where: { !$0.isTerminated }) {
            do {
                let canCapture = CGPreflightScreenCaptureAccess()
                let inventories = target.apps.filter { !$0.isTerminated }.map {
                    WindowInventoryTarget(owner: Self.owner(of: $0), isHidden: $0.isHidden)
                }
                let windows = try await accessibility.windows(for: inventories)
                guard !Task.isCancelled, session?.id == target.id else { return }
                if windows != previousWindows || canCapture != previousPermission {
                    capture.retain(owners: liveOwners, canCapture: canCapture)
                    previousWindows = windows
                    previousPermission = canCapture
                    let existing = Dictionary(uniqueKeysWithValues: previews.map { ($0.window.id, $0) })
                    let initial = windows.map { window in
                        if canCapture, let previous = existing[window.id], previous.window == window { return previous }
                        return WindowPreview(
                            window: window, picture: canCapture ? .loading : .unavailable("Screen Recording is off")
                        )
                    }
                    present(initial)
                    let captured = await capture.previews(for: windows, owners: target.owners, canCapture: canCapture)
                    guard !Task.isCancelled, session?.id == target.id else { return }
                    present(captured)
                }
            } catch is CancellationError {
                return
            } catch {
                guard session?.id == target.id else { return }
                previousWindows = nil
                present([])
            }
            do {
                try await Task.sleep(for: Self.inventoryInterval)
            } catch {
                return
            }
        }
        if session?.id == target.id { endSession() }
    }

    private func present(_ items: [WindowPreview]) {
        guard let session else { return }
        previews = items
        if let tileHover, !items.contains(where: { $0.window.id == tileHover.id }) { clearTileHover() }
        if items.isEmpty {
            panel.dismiss()
        } else {
            panel.show(appName: session.name, previews: items, geometry: session.geometry)
            scheduleOverlay()
        }
    }

    private func hover(windowID: UUID, entered: Bool) {
        if !entered {
            if tileHover?.id == windowID { clearTileHover() }
            return
        }
        guard panel.tileID(at: NSEvent.mouseLocation) == windowID,
              previews.contains(where: { $0.window.id == windowID }), tileHover?.id != windowID else { return }
        clearTileHover()
        let delay = hasShownOverlay ? Self.followingPreviewDelay : Self.firstPreviewDelay
        tileHover = TileHover(id: windowID, deadline: clock.now + delay)
        scheduleOverlay()
    }

    private func scheduleOverlay() {
        guard overlayTask == nil, let tileHover, presentedOverlay != tileHover.id,
              let preview = previews.first(where: { $0.window.id == tileHover.id }),
              preview.captureNumber != nil || preview.picture.still != nil else { return }
        overlayTask = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { overlayTask = nil } }
            await withTaskGroup(of: OverlayEvent.self) { group in
                group.addTask { [clock] in
                    try? await clock.sleep(until: tileHover.deadline)
                    return .deadline
                }
                group.addTask { [capture] in .fullSize(await capture.fullSize(for: preview)) }

                var canPresent = false
                var sharpest = preview.picture.still
                var shown: WindowStill?
                for await event in group {
                    guard !Task.isCancelled, self.tileHover?.id == tileHover.id,
                          panel.tileID(at: NSEvent.mouseLocation) == tileHover.id, CGPreflightScreenCaptureAccess()
                    else {
                        group.cancelAll()
                        return
                    }
                    switch event {
                    case .deadline: canPresent = true
                    case .fullSize(let still): if let still { sharpest = still }
                    }
                    guard canPresent, let still = sharpest, still !== shown else { continue }
                    overlay.show(image: still.image, at: still.frame, below: panel.windowNumber)
                    shown = still
                    presentedOverlay = tileHover.id
                    hasShownOverlay = true
                }
            }
        }
    }

    private func clearTileHover() {
        tileHover = nil
        presentedOverlay = nil
        overlayTask?.cancel()
        overlayTask = nil
        overlay.dismiss()
    }

    private func endSession() {
        guard session != nil else { return }
        session = nil
        inventoryTask?.cancel()
        inventoryTask = nil
        previews = []
        hasShownOverlay = false
        clearTileHover()
        panel.dismiss()
    }

    private func select(windowID: UUID) {
        guard !isSelecting, let session,
              let window = previews.first(where: { $0.window.id == windowID })?.window,
              let app = session.apps.first(where: { !$0.isTerminated && Self.owner(of: $0) == window.owner }) else { return }
        isSelecting = true
        endSession()
        Task {
            defer {
                isSelecting = false
                samplePointer()
            }
            do {
                if let number = window.windowNumber,
                   let destination = spaces.topology()?.location(for: spaces.memberships(of: number)), !destination.isCurrent {
                    guard await accessibility.ownsNumber(number, owner: window.owner),
                          try await missionControl.visit(destination.id) else { return }
                }
                guard !app.isTerminated else { return }
                try await accessibility.raise(window)
                if !app.isActive { _ = app.activate() }
            } catch {
                // A closed or unresponsive target ends this selection.
                return
            }
        }
    }
}

/// Wires the macOS preview helper's services and accessory UI.
@main
enum ProbeApplication {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let spaces = WindowSpaces()
        let previewOpacity = PreviewOpacity(defaults: .standard)
        let controller = ProbeController(
            dock: DockAccessibility(),
            accessibility: WindowAccessibility(windowNumbers: WindowNumberLookup(), spaces: spaces),
            capture: WindowCapture(),
            spaces: spaces,
            missionControl: MissionControl(spaces: spaces),
            panel: ProbePanel(),
            overlay: FullSizePreview(opacity: previewOpacity.alpha),
            previewOpacity: previewOpacity,
            permissions: NativePermissionRequests(
                accessibilityAllowed: { AXIsProcessTrusted() },
                recordingAllowed: { CGPreflightScreenCaptureAccess() },
                promptAccessibility: {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                },
                promptRecording: { _ = CGRequestScreenCaptureAccess() }
            ),
            loginLaunch: LoginLaunch(
                service: SMAppService.mainApp,
                isPackagedApplication: Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil,
                defaults: .standard
            )
        )
        app.delegate = controller
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(controller) { app.run() }
    }
}
