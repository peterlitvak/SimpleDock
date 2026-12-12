import CoreGraphics
import Foundation
import Testing

@testable import SimpleDock

/// Covers capture attribution for duplicate names, missing images, and ambiguous geometry.
struct WindowMatchingTests {
    private let finderPID: pid_t = 23
    private let alphaFrame = CGRect(x: 90, y: 130, width: 820, height: 390)
    private let betaFrame = CGRect(x: 270, y: 275, width: 950, height: 480)

    @Test func sameTitleUsesEachWindowsFrameEvenWhenBothAreMinimized() {
        let alpha = window(frame: alphaFrame)
        let beta = window(frame: betaFrame)
        let sources = [capture(id: 9, frame: betaFrame), capture(id: 7, frame: alphaFrame)]

        #expect(WindowMatching.match([alpha, beta], to: sources) == [alpha.id: 7, beta.id: 9])
    }

    @Test func identicalTitlesAndFramesStayUnmatched() {
        let alpha = window(frame: alphaFrame)
        let beta = window(frame: alphaFrame)
        let sources = [capture(id: 7, frame: alphaFrame), capture(id: 9, frame: alphaFrame)]

        #expect(WindowMatching.match([alpha, beta], to: sources).isEmpty)
        #expect(WindowMatching.match([alpha], to: sources).isEmpty)
        #expect(WindowMatching.match([alpha, beta], to: [sources[0]]).isEmpty)
    }

    @Test func windowNumberMatchesSameTitleAndFrameWithoutDependingOnInventoryOrder() {
        let alpha = window(frame: alphaFrame, number: 7)
        let beta = window(frame: alphaFrame, number: 9)
        let sources = [capture(id: 9, frame: alphaFrame), capture(id: 7, frame: alphaFrame)]

        #expect(WindowMatching.match([alpha, beta], to: sources) == [alpha.id: 7, beta.id: 9])
    }

    @Test func windowNumberSurvivesRenameAndRequiresTheSameOwner() {
        let alpha = window(frame: nil, number: 7)
        let renamed = capture(id: 7, frame: alphaFrame, title: "Renamed")
        let differentOwner = capture(id: 7, frame: alphaFrame, processID: 91)

        #expect(WindowMatching.match([alpha], to: [renamed]) == [alpha.id: 7])
        #expect(WindowMatching.match([alpha], to: [differentOwner]).isEmpty)
        #expect(WindowMatching.match([alpha], to: [capture(id: 9, frame: alphaFrame)]).isEmpty)
    }

    @Test func anUnnumberedSiblingCannotBorrowAClaimedSurface() {
        let alpha = window(frame: alphaFrame, number: 7)
        let beta = window(frame: alphaFrame)
        let claimedSurface = capture(id: 7, frame: alphaFrame)
        let otherSurface = capture(id: 9, frame: alphaFrame)

        #expect(WindowMatching.match([alpha, beta], to: [claimedSurface]) == [alpha.id: 7])
        #expect(WindowMatching.match([alpha, beta], to: [claimedSurface, otherSurface]) == [alpha.id: 7, beta.id: 9])
    }

    @Test func duplicateWindowNumberClaimsStayUnmatched() {
        let alpha = window(frame: alphaFrame, number: 7)
        let beta = window(frame: betaFrame, number: 7)
        let surface = capture(id: 7, frame: alphaFrame)

        #expect(WindowMatching.match([alpha, beta], to: [surface]).isEmpty)
        #expect(WindowMatching.match([alpha], to: [surface, surface]).isEmpty)
    }

    @Test func missingTitleCanMatchWithinFrameToleranceAndTheSameProcess() {
        let alpha = window(frame: alphaFrame)
        let offset = alphaFrame.offsetBy(dx: 1, dy: -1)
        let sources = [capture(id: 7, frame: offset, title: nil), capture(id: 9, frame: offset, processID: 91)]

        #expect(WindowMatching.match([alpha], to: sources) == [alpha.id: 7])
    }

    @Test func missingGeometryAndMismatchedTitleDoNotBorrowAThumbnail() {
        let alpha = window(frame: alphaFrame)
        let withoutFrame = window(frame: nil)
        let sources = [capture(id: 7, frame: alphaFrame, title: "Other folder")]

        #expect(WindowMatching.match([alpha, withoutFrame], to: sources).isEmpty)
        #expect(WindowMatching.match([withoutFrame], to: [capture(id: 9, frame: alphaFrame)]).isEmpty)
    }

    private func window(frame: CGRect?, number: CGWindowID? = nil) -> ApplicationWindow {
        ApplicationWindow(
            id: UUID(), owner: WindowOwner(processID: finderPID, launchDate: nil), windowNumber: number,
            title: "Inbox", frame: frame, isMinimized: true, isHidden: false
        )
    }

    private func capture(id: CGWindowID, frame: CGRect, title: String? = "Inbox", processID: pid_t? = nil) -> CaptureWindow {
        CaptureWindow(id: id, processID: processID ?? finderPID, title: title, frame: frame)
    }
}
