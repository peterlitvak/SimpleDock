import ApplicationServices
import Foundation

/// A running application's Dock icon in the Accessibility coordinate system.
struct DockIcon: Sendable {
    let bundlePath: String
    let frame: CGRect
}

/// The native order of identical bundle URLs in the Dock's application list.
struct DockIconPosition: Equatable, Sendable {
    let index: Int
    let count: Int

    /// One icon represents the group. Separate icons pair with the workspace's instance order.
    func instances<T>(from candidates: [T]) -> [T] {
        if count == 1 && index == 0 { return candidates }
        guard count == candidates.count, candidates.indices.contains(index) else { return [] }
        return [candidates[index]]
    }
}

/// Reads the topmost Accessibility element at the pointer without blocking AppKit.
actor DockAccessibility {
    private let system = AXUIElementCreateSystemWide()

    /// Resolves an application icon owned by the running Dock process.
    func icon(at point: CGPoint, dockProcessID: pid_t) -> DockIcon? {
        guard let hit = element(at: point, dockProcessID: dockProcessID) else { return nil }

        let attributes = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXURLAttribute, kAXIsApplicationRunningAttribute,
            kAXPositionAttribute, kAXSizeAttribute,
        ]
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(hit, attributes as CFArray, [], &values) == .success,
              let details = values as? [Any], details.count == attributes.count else { return nil }
        let metadata = Dictionary(uniqueKeysWithValues: zip(attributes, details))
        guard metadata[kAXRoleAttribute] as? String == kAXDockItemRole,
              metadata[kAXSubroleAttribute] as? String == kAXApplicationDockItemSubrole,
              metadata[kAXIsApplicationRunningAttribute] as? Bool == true,
              let url = metadata[kAXURLAttribute] as? URL, url.isFileURL,
              let frame = AccessibilityGeometry.frame(
                position: metadata[kAXPositionAttribute], size: metadata[kAXSizeAttribute]
              ), frame.contains(point) else { return nil }
        return DockIcon(bundlePath: url.resolvingSymlinksInPath().standardizedFileURL.path, frame: frame)
    }

    /// Reads sibling order only when multiple running processes share the same bundle URL.
    func position(of icon: DockIcon, at point: CGPoint, dockProcessID: pid_t) -> DockIconPosition? {
        guard let hit = element(at: point, dockProcessID: dockProcessID),
              let parent = AccessibilityValues.read(hit, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID()
        else { return nil }
        let siblings = AccessibilityValues.children(of: parent as! AXUIElement).filter { element in
            guard AccessibilityValues.read(element, kAXSubroleAttribute) as? String == kAXApplicationDockItemSubrole,
                  AccessibilityValues.read(element, kAXIsApplicationRunningAttribute) as? Bool == true,
                  let url = AccessibilityValues.read(element, kAXURLAttribute) as? URL, url.isFileURL else { return false }
            return url.resolvingSymlinksInPath().standardizedFileURL.path == icon.bundlePath
        }
        guard let index = siblings.firstIndex(where: { CFEqual($0, hit) }) else { return nil }
        return DockIconPosition(index: index, count: siblings.count)
    }

    private func element(at point: CGPoint, dockProcessID: pid_t) -> AXUIElement? {
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit)
        guard result == .success, let hit else { return nil }
        var processID: pid_t = 0
        guard AXUIElementGetPid(hit, &processID) == .success, processID == dockProcessID else { return nil }
        return hit
    }
}

/// Decodes the position and size attributes shared by Dock icons and app windows.
enum AccessibilityGeometry {
    static func frame(of element: AXUIElement) -> CGRect? {
        frame(position: AccessibilityValues.read(element, kAXPositionAttribute), size: AccessibilityValues.read(element, kAXSizeAttribute))
    }

    static func frame(position: Any?, size: Any?) -> CGRect? {
        guard let position = position.map({ $0 as CFTypeRef }), let size = size.map({ $0 as CFTypeRef }),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var dimensions = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &dimensions),
              origin.x.isFinite, origin.y.isFinite,
              dimensions.width.isFinite, dimensions.height.isFinite,
              dimensions.width > 0, dimensions.height > 0 else { return nil }
        return CGRect(origin: origin, size: dimensions)
    }
}

/// Reads common attributes from Accessibility elements published by macOS.
enum AccessibilityValues {
    static func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    static func children(of element: AXUIElement) -> [AXUIElement] {
        read(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    static func identifier(of element: AXUIElement) -> String? {
        read(element, kAXIdentifierAttribute) as? String
    }
}
