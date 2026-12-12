import CoreGraphics
import Foundation
import Testing

@testable import SimpleDock

/// Checks the reference build's ordering and the native Dock grouping contract.
struct SpaceInventoryTests {
    @Test func currentSpacePrecedesAnOlderRemoteWindow() {
        let olderRemote = window(17, current: false)
        let newerRemote = window(30, current: false)
        let olderLocal = window(22, current: true)
        let newerLocal = window(28, current: true)

        #expect(WindowOrdering.sorted([newerRemote, newerLocal, olderRemote, olderLocal]).map(\.id) ==
                [olderLocal, newerLocal, olderRemote, newerRemote].map(\.id))
    }

    @Test func prefersMembershipOnAnyVisibleDisplayAndLabelsAnInactiveSpace() {
        let topology = SpaceTopology(displays: [
            .init(identifier: "primary", current: 1, spaces: [1, 2]),
            .init(identifier: "second", current: 5, spaces: [3, 5]),
        ])

        #expect(topology.location(for: [2, 5]) == WindowSpace(id: 5, number: 4, isCurrent: true))
        #expect(topology.location(for: [2]) == WindowSpace(id: 2, number: 2, isCurrent: false))
        #expect(topology.location(for: [99]) == nil)
        #expect(topology.display(containing: 5)?.identifier == "second")
    }

    @Test func oneDockIconShowsTheGroupAndTwoIconsKeepTheirInstancesSeparate() {
        let running = [48, 21]

        #expect(DockIconPosition(index: 0, count: 1).instances(from: running) == running)
        #expect(DockIconPosition(index: 0, count: 2).instances(from: running) == [48])
        #expect(DockIconPosition(index: 1, count: 2).instances(from: running) == [21])
        #expect(DockIconPosition(index: 1, count: 3).instances(from: running).isEmpty)
    }

    private func window(_ number: CGWindowID, current: Bool) -> ApplicationWindow {
        ApplicationWindow(
            id: UUID(), owner: WindowOwner(processID: 54, launchDate: nil), windowNumber: number,
            title: "Draft", frame: nil, isMinimized: false, isHidden: false,
            space: WindowSpace(id: current ? 3 : 4, number: current ? 1 : 2, isCurrent: current)
        )
    }
}
