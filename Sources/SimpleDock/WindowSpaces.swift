import CoreGraphics
import Darwin
import Foundation

typealias DesktopSpaceID = UInt64

/// The Space shown in a window's preview and used when selecting it.
struct WindowSpace: Equatable, Sendable {
    let id: DesktopSpaceID
    let number: Int
    let isCurrent: Bool
}

/// A read-only view of the active and available Spaces for each display.
struct SpaceTopology: Equatable, Sendable {
    struct Display: Equatable, Sendable {
        let identifier: String
        let current: DesktopSpaceID
        let spaces: [DesktopSpaceID]
    }

    let displays: [Display]

    func location(for memberships: Set<DesktopSpaceID>) -> WindowSpace? {
        let current = Set(displays.map(\.current))
        let spaces = displays.flatMap(\.spaces)
        let selected = spaces.first { memberships.contains($0) && current.contains($0) }
            ?? spaces.first { memberships.contains($0) }
        guard let selected, let index = spaces.firstIndex(of: selected) else { return nil }
        return WindowSpace(id: selected, number: index + 1, isCurrent: current.contains(selected))
    }

    func display(containing space: DesktopSpaceID) -> Display? {
        displays.first { $0.spaces.contains(space) }
    }
}

/// Reads WindowServer Space metadata when the optional macOS symbols are available.
/// This interface never changes the active Space or moves a window.
final class WindowSpaces: Sendable {
    private typealias Connection = @convention(c) () -> Int32
    private typealias CopyDisplays = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopyMemberships = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private static let allSpacesMask: Int32 = 7

    private let connection: Connection?
    private let copyDisplays: CopyDisplays?
    private let copyMemberships: CopyMemberships?

    init() {
        guard let library = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL) else {
            connection = nil
            copyDisplays = nil
            copyMemberships = nil
            return
        }
        // The framework is a system dependency of AppKit. Its functions stay linked after this lookup.
        defer { dlclose(library) }
        connection = dlsym(library, "SLSMainConnectionID").map { unsafeBitCast($0, to: Connection.self) }
        copyDisplays = dlsym(library, "SLSCopyManagedDisplaySpaces").map { unsafeBitCast($0, to: CopyDisplays.self) }
        copyMemberships = dlsym(library, "SLSCopySpacesForWindows").map { unsafeBitCast($0, to: CopyMemberships.self) }
    }

    /// Returns nil when the active topology cannot be interpreted safely.
    func topology() -> SpaceTopology? {
        guard let connection, let copyDisplays,
              let results = copyDisplays(connection())?.takeRetainedValue() as? [[String: Any]] else { return nil }
        let displays = results.compactMap(Self.display(from:))
        guard !displays.isEmpty, displays.count == results.count else { return nil }
        return SpaceTopology(displays: displays)
    }

    /// Returns only the Space IDs associated with the supplied WindowServer number.
    func memberships(of windowNumber: CGWindowID) -> Set<DesktopSpaceID> {
        guard let connection, let copyMemberships,
              let result = copyMemberships(connection(), Self.allSpacesMask, [NSNumber(value: windowNumber)] as CFArray)?
                .takeRetainedValue() as? [NSNumber] else { return [] }
        return Set(result.map(\.uint64Value))
    }

    private static func display(from record: [String: Any]) -> SpaceTopology.Display? {
        guard let identifier = record["Display Identifier"] as? String,
              let active = record["Current Space"] as? [String: Any], let current = spaceID(active),
              let records = record["Spaces"] as? [[String: Any]] else { return nil }
        let spaces = records.compactMap(spaceID(_:))
        guard spaces.count == records.count, spaces.contains(current) else { return nil }
        return SpaceTopology.Display(identifier: identifier, current: current, spaces: spaces)
    }

    private static func spaceID(_ record: [String: Any]) -> DesktopSpaceID? {
        guard let number = (record["ManagedSpaceID"] ?? record["id64"]) as? NSNumber, number.uint64Value != 0 else { return nil }
        return number.uint64Value
    }
}
