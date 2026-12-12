import CoreGraphics
import Foundation

/// Identifies one launch of an application. A reused process ID starts a new inventory.
struct WindowOwner: Hashable, Sendable {
    let processID: pid_t
    let launchDate: Date?
}

/// The independently observable state of one process represented by a Dock icon.
struct WindowInventoryTarget: Sendable {
    let owner: WindowOwner
    let isHidden: Bool
}

/// A window selection target and the information read from its Accessibility element.
struct ApplicationWindow: Equatable, Sendable {
    let id: UUID
    let owner: WindowOwner
    let windowNumber: CGWindowID?
    let title: String?
    let frame: CGRect?
    let isMinimized: Bool?
    let isHidden: Bool
    var isFrontWindow = false
    var space: WindowSpace?
    var discoveryOrder: UInt64 = 0
}

/// Reproduces the reference build's current-Space-first and ascending window-number order.
enum WindowOrdering {
    static func sorted(_ windows: [ApplicationWindow]) -> [ApplicationWindow] {
        windows.sorted { first, second in
            let firstGroup = first.space?.isCurrent == false ? 1 : 0
            let secondGroup = second.space?.isCurrent == false ? 1 : 0
            if firstGroup != secondGroup { return firstGroup < secondGroup }
            let firstNumber = first.windowNumber ?? CGWindowID.max
            let secondNumber = second.windowNumber ?? CGWindowID.max
            if firstNumber != secondNumber { return firstNumber < secondNumber }
            return first.discoveryOrder < second.discoveryOrder
        }
    }
}

/// The metadata needed to associate a ScreenCaptureKit window with a Finder window.
struct CaptureWindow {
    let id: CGWindowID
    let processID: pid_t
    let title: String?
    let frame: CGRect
}

/// Associates Accessibility windows with their capture surfaces.
enum WindowMatching {
    private static let frameTolerance: CGFloat = 2

    /// Uses window number and owner when known, then unique geometry and title for unnumbered windows.
    static func match(_ windows: [ApplicationWindow], to captures: [CaptureWindow]) -> [UUID: CGWindowID] {
        let capturesByID = Dictionary(grouping: captures, by: \.id)
        let numberedWindows = windows.compactMap { window in window.windowNumber.map { ($0, window) } }
        let claimsByID = Dictionary(grouping: numberedWindows, by: \.0)
        var pairs: [UUID: CGWindowID] = [:]

        for (number, claims) in claimsByID {
            guard claims.count == 1, let window = claims.first?.1,
                  let sources = capturesByID[number], sources.count == 1,
                  sources.first?.processID == window.owner.processID else { continue }
            pairs[window.id] = number
        }

        let unclaimedCaptures = captures.filter { claimsByID[$0.id] == nil && capturesByID[$0.id]?.count == 1 }
        var capturesByWindow: [UUID: [CGWindowID]] = [:]
        var windowsByCapture: [CGWindowID: [UUID]] = [:]

        for window in windows where window.windowNumber == nil {
            guard let frame = window.frame else { continue }
            for capture in unclaimedCaptures where capture.processID == window.owner.processID {
                if let title = window.title, let captureTitle = capture.title, title != captureTitle {
                    continue
                }
                guard framesMatch(frame, capture.frame) else { continue }
                capturesByWindow[window.id, default: []].append(capture.id)
                windowsByCapture[capture.id, default: []].append(window.id)
            }
        }

        for (windowID, captureIDs) in capturesByWindow {
            guard captureIDs.count == 1,
                  let captureID = captureIDs.first,
                  windowsByCapture[captureID]?.count == 1 else { continue }
            pairs[windowID] = captureID
        }
        return pairs
    }

    private static func framesMatch(_ first: CGRect, _ second: CGRect) -> Bool {
        abs(first.minX - second.minX) <= frameTolerance &&
        abs(first.minY - second.minY) <= frameTolerance &&
        abs(first.width - second.width) <= frameTolerance &&
        abs(first.height - second.height) <= frameTolerance
    }
}
