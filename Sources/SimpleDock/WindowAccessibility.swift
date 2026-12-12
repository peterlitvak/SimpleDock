import ApplicationServices
import Foundation

/// Enumerates and raises application windows while keeping Accessibility calls off the UI thread.
actor WindowAccessibility {
    private struct Entry {
        let window: ApplicationWindow
        let element: AXUIElement?
    }

    private enum ReadError: LocalizedError {
        case operation(String, AXError)
        case invalidResponse
        case removedWindow
        case restoreTimeout

        var errorDescription: String? {
            switch self {
            case let .operation(description, error):
                "\(description) failed (Accessibility error \(error.rawValue))."
            case .invalidResponse:
                "The app returned incomplete window information."
            case .removedWindow:
                "That window is no longer available."
            case .restoreTimeout:
                "The app did not finish restoring the selected window."
            }
        }
    }

    private static let messagingTimeout: Float = 0.5
    private static let restoreTimeout = Duration.seconds(2)
    private static let restorePollInterval = Duration.milliseconds(80)
    private let windowNumbers: WindowNumberLookup
    private let spaces: WindowSpaces
    private var entriesByOwner: [WindowOwner: [Entry]] = [:]
    private var discoveryOrder: UInt64 = 0

    init(windowNumbers: WindowNumberLookup, spaces: WindowSpaces) {
        self.windowNumbers = windowNumbers
        self.spaces = spaces
    }

    /// Accepts document windows, including ones reported as dialogs after minimizing or hiding.
    static func includesWindow(
        role: String?, subrole: String?, isMinimized: Bool?, isHidden: Bool = false, hasMinimizeControl: Bool = false
    ) -> Bool {
        guard role == kAXWindowRole else { return false }
        switch subrole {
        case kAXStandardWindowSubrole: return true
        case kAXDialogSubrole: return isMinimized == true || (isHidden && hasMinimizeControl)
        case nil, kAXUnknownSubrole: return isMinimized != nil
        default: return false
        }
    }

    /// Discards selection handles for apps no longer running.
    func retain(owners: Set<WindowOwner>) {
        entriesByOwner = entriesByOwner.filter { owners.contains($0.key) }
    }

    /// Reads all processes represented by one Dock icon and merges their off-Space windows.
    func windows(for targets: [WindowInventoryTarget]) throws -> [ApplicationWindow] {
        try check(
            AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), Self.messagingTimeout),
            "Setting the Accessibility timeout"
        )
        let topology = spaces.topology()
        let windowList = topology?.displays.contains { $0.spaces.count > 1 } == true
            ? remoteSurfaces(for: Set(targets.map(\.owner.processID))) : [:]
        var result: [ApplicationWindow] = []
        var failure: Error?
        for target in targets {
            try Task.checkCancellation()
            do {
                result += try windows(for: target, topology: topology, remoteSurfaces: windowList[target.owner.processID] ?? [])
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = error
            }
        }
        if result.isEmpty, let failure { throw failure }
        return WindowOrdering.sorted(result)
    }

    private func windows(for target: WindowInventoryTarget, topology: SpaceTopology?,
                         remoteSurfaces: [[String: Any]]) throws -> [ApplicationWindow] {
        let owner = target.owner
        let elements = try windowElements(for: owner)
        let front = frontWindow(for: owner)
        var nextEntries: [Entry] = []
        var usedIDs: Set<UUID> = []
        for element in elements {
            try Task.checkCancellation()
            if nextEntries.contains(where: { $0.element.map { CFEqual($0, element) } == true }) { continue }
            if var window = try describe(element, owner: owner, isHidden: target.isHidden, usedIDs: usedIDs) {
                window.isFrontWindow = front.map { CFEqual($0, element) } ?? false
                window.space = window.windowNumber.flatMap { topology?.location(for: spaces.memberships(of: $0)) }
                nextEntries.append(Entry(window: window, element: element))
                usedIDs.insert(window.id)
            }
        }
        var known = Set(nextEntries.compactMap(\.window.windowNumber))
        for record in remoteSurfaces {
            try Task.checkCancellation()
            if let window = describeRemote(record, owner: owner, isHidden: target.isHidden, topology: topology, known: known) {
                nextEntries.append(Entry(window: window, element: nil))
                if let number = window.windowNumber { known.insert(number) }
            }
        }
        entriesByOwner[owner] = nextEntries
        return nextEntries.map(\.window)
    }

    /// Validates the window-number owner before a click may activate another Space.
    func ownsNumber(_ number: CGWindowID, owner: WindowOwner) -> Bool {
        // The per-number Quartz query can omit a window while its Space is inactive.
        return remoteSurfaces(for: [owner.processID])[owner.processID]?.contains {
            $0[kCGWindowNumber as String] as? CGWindowID == number
        } == true
    }

    /// Restores and raises the tile's exact target after its Space is active.
    func raise(_ window: ApplicationWindow) async throws {
        let candidates = try windowElements(for: window.owner)
        let old = entriesByOwner[window.owner]?.first { $0.window.id == window.id }?.element
        let existing = old.flatMap { element in
            candidates.first { CFEqual($0, element) }
        }
        let target: AXUIElement?
        if let number = window.windowNumber {
            if let existing, windowNumbers.number(for: existing) == number {
                target = existing
            } else {
                let matching = candidates.filter { windowNumbers.number(for: $0) == number }
                target = matching.count == 1 ? matching.first : nil
            }
        } else {
            target = existing
        }
        guard let target else { throw ReadError.removedWindow }
        if try minimizedState(of: target) == true {
            try check(
                AXUIElementSetAttributeValue(target, kAXMinimizedAttribute as CFString, kCFBooleanFalse),
                "Restoring the selected window"
            )
            try await raiseAfterRestore(target)
        } else {
            try check(AXUIElementPerformAction(target, kAXRaiseAction as CFString), "Raising the selected window")
        }
    }

    private func windowElements(for owner: WindowOwner) throws -> [AXUIElement] {
        let app = AXUIElementCreateApplication(owner.processID)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
        if result == .noValue || result == .attributeUnsupported { return [] }
        try check(result, "Reading the app's windows")
        guard let elements = value as? [AXUIElement] else { throw ReadError.invalidResponse }
        return elements
    }

    private func frontWindow(for owner: WindowOwner) -> AXUIElement? {
        let app = AXUIElementCreateApplication(owner.processID)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func minimizedState(of element: AXUIElement) throws -> Bool? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &value)
        if result == .cannotComplete || result == .attributeUnsupported || result == .noValue { return nil }
        if result == .invalidUIElement { throw ReadError.removedWindow }
        try check(result, "Reading the window's minimized state")
        guard let isMinimized = value as? Bool else { throw ReadError.invalidResponse }
        return isMinimized
    }

    private func raiseAfterRestore(_ element: AXUIElement) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + Self.restoreTimeout

        // Finder can reject AXRaise while its restore animation is still in progress.
        repeat {
            if try minimizedState(of: element) != true {
                let result = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
                if result != .cannotComplete {
                    try check(result, "Raising the restored Finder window")
                    return
                }
            }
            try await Task.sleep(for: Self.restorePollInterval)
        } while clock.now < deadline

        throw ReadError.restoreTimeout
    }

    private func describe(_ element: AXUIElement, owner: WindowOwner, isHidden: Bool,
                          usedIDs: Set<UUID>) throws -> ApplicationWindow? {
        let attributes = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXPositionAttribute,
            kAXSizeAttribute, kAXMinimizedAttribute, kAXMinimizeButtonAttribute,
        ]
        var values: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(element, attributes as CFArray, [], &values)
        if result == .invalidUIElement { return nil }
        try check(result, "Reading window details")
        guard let details = values as? [Any], details.count == attributes.count else {
            throw ReadError.invalidResponse
        }
        let attributesByName = Dictionary(uniqueKeysWithValues: zip(attributes, details))
        let isMinimized = attributesByName[kAXMinimizedAttribute] as? Bool
        let role = attributesByName[kAXRoleAttribute] as? String
        let subrole = attributesByName[kAXSubroleAttribute] as? String
        let minimizeControl = attributesByName[kAXMinimizeButtonAttribute].map { $0 as CFTypeRef }
        let hasMinimizeControl = minimizeControl.map { CFGetTypeID($0) == AXUIElementGetTypeID() } ?? false
        guard Self.includesWindow(
            role: role, subrole: subrole, isMinimized: isMinimized, isHidden: isHidden, hasMinimizeControl: hasMinimizeControl
        ) else { return nil }

        let windowNumber = windowNumbers.number(for: element)
        let existing = entriesByOwner[owner]?.first { entry in
            guard !usedIDs.contains(entry.window.id) else { return false }
            if let previousNumber = entry.window.windowNumber, let windowNumber, previousNumber != windowNumber {
                return false
            }
            if let previous = entry.element { return CFEqual(previous, element) }
            return windowNumber != nil && entry.window.windowNumber == windowNumber
        }?.window
        let title = (attributesByName[kAXTitleAttribute] as? String)?.trimmingCharacters(in: .controlCharacters)
        return withIdentity(ApplicationWindow(
            id: existing?.id ?? UUID(),
            owner: owner,
            windowNumber: windowNumber,
            title: title?.isEmpty == false ? title : nil,
            frame: AccessibilityGeometry.frame(position: attributesByName[kAXPositionAttribute], size: attributesByName[kAXSizeAttribute]),
            isMinimized: isMinimized,
            isHidden: isHidden
        ), previous: existing)
    }

    private func remoteSurfaces(for owners: Set<pid_t>) -> [pid_t: [[String: Any]]] {
        let descriptions = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
        var windows: [pid_t: [[String: Any]]] = [:]
        for description in descriptions {
            guard let processID = description[kCGWindowOwnerPID as String] as? pid_t,
                  owners.contains(processID), description[kCGWindowLayer as String] as? Int == 0 else { continue }
            windows[processID, default: []].append(description)
        }
        return windows
    }

    private func describeRemote(_ record: [String: Any], owner: WindowOwner, isHidden: Bool,
                                topology: SpaceTopology?, known: Set<CGWindowID>) -> ApplicationWindow? {
        guard let number = record[kCGWindowNumber as String] as? CGWindowID, !known.contains(number),
              let space = topology?.location(for: spaces.memberships(of: number)), !space.isCurrent,
              let bounds = record[kCGWindowBounds as String] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), !frame.isEmpty else { return nil }
        let matches = entriesByOwner[owner]?.filter { $0.window.windowNumber == number } ?? []
        let previous = matches.count == 1 ? matches.first?.window : nil
        let title = record[kCGWindowName as String] as? String ?? previous?.title
        guard let title, !title.isEmpty else { return nil }
        return withIdentity(ApplicationWindow(
            id: previous?.id ?? UUID(), owner: owner, windowNumber: number, title: title, frame: frame,
            isMinimized: previous?.isMinimized, isHidden: isHidden, space: space
        ), previous: previous)
    }

    private func withIdentity(_ window: ApplicationWindow, previous: ApplicationWindow?) -> ApplicationWindow {
        var result = window
        if let previous {
            result.discoveryOrder = previous.discoveryOrder
        } else {
            discoveryOrder += 1
            result.discoveryOrder = discoveryOrder
        }
        return result
    }

    private func check(_ error: AXError, _ description: String) throws {
        guard error == .success else { throw ReadError.operation(description, error) }
    }
}
