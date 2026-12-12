import Testing

@testable import SimpleDock

/// Exercises startup and explicit retries without changing the account's privacy decisions.
@MainActor
struct NativePermissionRequestsTests {
    @MainActor
    private final class SystemState {
        var accessibility = false
        var recording = false
        var prompts: [String] = []

        func launch() -> NativePermissionRequests {
            NativePermissionRequests(
                accessibilityAllowed: { self.accessibility }, recordingAllowed: { self.recording },
                promptAccessibility: { self.prompts.append("Accessibility") },
                promptRecording: { self.prompts.append("ScreenCapture") }
            )
        }
    }

    @Test func freshInstallAndReinstallEachRequestBothPermissionsNatively() {
        let system = SystemState()
        for _ in 0..<2 {
            system.accessibility = false
            system.recording = false
            system.prompts = []
            let startup = system.launch()
            #expect(!startup.requestMissingAtStartup())
            #expect(!startup.requestMissingAtStartup())
            #expect(system.prompts == ["Accessibility"])
            system.accessibility = true
            #expect(startup.requestMissingAtStartup())
            #expect(startup.requestMissingAtStartup())
            #expect(system.prompts == ["Accessibility", "ScreenCapture"])
            system.recording = true
            #expect(system.launch().requestMissingAtStartup())
            #expect(system.prompts == ["Accessibility", "ScreenCapture"])
        }
    }

    @Test func asksOnlyForMissingAccessAndHonorsExplicitMenuRetries() {
        let system = SystemState()
        system.recording = true
        #expect(system.launch().requestMissingAtStartup())
        #expect(system.prompts == ["Accessibility"])

        system.recording = false
        let startup = system.launch()
        #expect(!startup.requestMissingAtStartup())
        startup.requestScreenRecording()
        system.accessibility = true
        #expect(startup.requestMissingAtStartup())
        #expect(system.prompts == ["Accessibility", "Accessibility", "ScreenCapture"])
        startup.requestAccessibility()
        startup.requestScreenRecording()
        #expect(Array(system.prompts.suffix(2)) == ["Accessibility", "ScreenCapture"])
    }
}
