import AppKit
import Testing

@testable import SimpleDock

/// Exercises the saved preference and the menu action that updates the full-size preview.
@MainActor
struct PreviewOpacityTests {
    @Test func startsAtNinetyFivePercentAndKeepsValuesWithinTheSliderRange() throws {
        let suiteName = "simple-dock.opacity-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let opacity = PreviewOpacity(defaults: defaults)

        #expect(opacity.percentage == 95)
        #expect(opacity.alpha == 0.95)

        opacity.percentage = -1
        #expect(opacity.percentage == 0)
        #expect(opacity.alpha == 0)

        opacity.percentage = 101
        #expect(opacity.percentage == 100)
        #expect(opacity.alpha == 1)
    }

    @Test func movingTheSliderUpdatesThePreviewAndRestoresTheLastSelectionOnLaunch() throws {
        _ = NSApplication.shared
        let suiteName = "simple-dock.opacity-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let opacity = PreviewOpacity(defaults: defaults)
        let overlay = FullSizePreview(opacity: opacity.alpha)
        let view = PreviewOpacityMenuView(opacity: opacity) { overlay.opacity = $0 }
        let slider = try #require(view.subviews.compactMap { $0 as? NSSlider }.first)
        view.layoutSubtreeIfNeeded()

        #expect(slider.doubleValue == 95)
        #expect(abs(overlay.opacity - 0.95) < 0.001)
        #expect(slider.frame.width > 0 && view.bounds.contains(slider.frame))

        slider.doubleValue = 24.6
        #expect(slider.sendAction(slider.action, to: slider.target))
        #expect(overlay.opacity == 0.25)
        #expect(view.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "25%" })

        let savedDefaults = try #require(UserDefaults(suiteName: suiteName))
        let restoredOpacity = PreviewOpacity(defaults: savedDefaults)
        let restoredOverlay = FullSizePreview(opacity: restoredOpacity.alpha)
        let reopened = PreviewOpacityMenuView(opacity: restoredOpacity) { _ in }
        let restoredSlider = try #require(reopened.subviews.compactMap { $0 as? NSSlider }.first)
        #expect(restoredSlider.doubleValue == 25)
        #expect(restoredOverlay.opacity == 0.25)
    }
}
