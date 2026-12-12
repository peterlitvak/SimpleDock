import AppKit
import ApplicationServices

/// Uses the system's Mission Control controls to visit a Space after a preview is clicked.
/// The selection is verified against the WindowServer topology before raising a window.
@MainActor
final class MissionControl {
    private static let appURL = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
    private static let controlPoll = Duration.milliseconds(50)
    private static let transitionTimeout = Duration.seconds(2)
    private static let displayIdentifier = "mc.display"
    private static let spacesIdentifier = "mc.spaces"
    private static let listIdentifier = "mc.spaces.list"

    private let spaces: WindowSpaces
    private let clock = ContinuousClock()

    init(spaces: WindowSpaces) {
        self.spaces = spaces
    }

    /// Returns true once the requested display is showing the requested Space.
    func visit(_ space: DesktopSpaceID) async throws -> Bool {
        guard let target = spaces.topology()?.display(containing: space) else { return false }
        if target.current == space { return true }

        let openedHere = displayGroups().isEmpty
        if openedHere { try await toggle() }
        do {
            if try await choose(space), try await becameActive(space) { return true }
        } catch {
            if openedHere, !displayGroups().isEmpty { try? await toggle() }
            throw error
        }
        if openedHere, !displayGroups().isEmpty { try? await toggle() }
        return false
    }

    private func choose(_ space: DesktopSpaceID) async throws -> Bool {
        let deadline = clock.now + Self.transitionTimeout
        repeat {
            guard let topology = spaces.topology(), let display = topology.display(containing: space),
                  let index = display.spaces.firstIndex(of: space) else { return false }
            let groups = displayGroups()
            if let group = group(for: display.identifier, among: groups),
               let buttons = spaceButtons(in: group), buttons.count == display.spaces.count,
               spaces.topology()?.display(containing: space)?.spaces == display.spaces {
                let result = AXUIElementPerformAction(buttons[index], kAXPressAction as CFString)
                return result == .success || result == .cannotComplete
            }
            try await Task.sleep(for: Self.controlPoll)
        } while clock.now < deadline
        return false
    }

    private func becameActive(_ space: DesktopSpaceID) async throws -> Bool {
        let deadline = clock.now + Self.transitionTimeout
        repeat {
            if spaces.topology()?.display(containing: space)?.current == space, displayGroups().isEmpty { return true }
            try await Task.sleep(for: Self.controlPoll)
        } while clock.now < deadline
        return false
    }

    private func toggle() async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        _ = try await NSWorkspace.shared.openApplication(at: Self.appURL, configuration: configuration)
    }

    private func displayGroups() -> [AXUIElement] {
        let publishers = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == "com.apple.dock" || $0.bundleURL?.lastPathComponent == "WindowManager.app"
        }
        for publisher in publishers {
            let root = AXUIElementCreateApplication(publisher.processIdentifier)
            let children = AccessibilityValues.children(of: root)
            let missionControl = children.first { AccessibilityValues.identifier(of: $0) == "mc" }
            let groups = (missionControl.map(AccessibilityValues.children(of:)) ?? children).filter {
                AccessibilityValues.identifier(of: $0) == Self.displayIdentifier
            }
            if !groups.isEmpty { return groups }
        }
        return []
    }

    private func group(for identifier: String, among groups: [AXUIElement]) -> AXUIElement? {
        if groups.count == 1, NSScreen.screens.count == 1 { return groups.first }
        guard let screen = NSScreen.screens.first(where: { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            let displayID = CGDirectDisplayID(number.uint32Value)
            if identifier == "Main" { return displayID == CGMainDisplayID() }
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return false }
            return (CFUUIDCreateString(nil, uuid) as String).caseInsensitiveCompare(identifier) == .orderedSame
        }), let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }

        let bounds = CGDisplayBounds(CGDirectDisplayID(number.uint32Value))
        let matching = groups.filter { group in
            guard let frame = AccessibilityGeometry.frame(of: group) else { return false }
            return frame.equalTo(bounds)
        }
        return matching.count == 1 ? matching.first : nil
    }

    private func spaceButtons(in group: AXUIElement) -> [AXUIElement]? {
        guard let spaces = AccessibilityValues.children(of: group).first(where: {
            AccessibilityValues.identifier(of: $0) == Self.spacesIdentifier
        }), let list = AccessibilityValues.children(of: spaces).first(where: {
            AccessibilityValues.identifier(of: $0) == Self.listIdentifier
        }) else { return nil }
        return AccessibilityValues.children(of: list).filter {
            AccessibilityValues.read($0, kAXRoleAttribute) as? String == kAXButtonRole
        }
    }
}
