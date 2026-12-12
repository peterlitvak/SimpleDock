/// Sequences macOS permission prompts for one app process.
@MainActor
final class NativePermissionRequests {
    private let accessibilityAllowed: () -> Bool
    private let recordingAllowed: () -> Bool
    private let promptAccessibility: () -> Void
    private let promptRecording: () -> Void
    private var askedAccessibility = false
    private var askedRecording = false

    init(
        accessibilityAllowed: @escaping () -> Bool, recordingAllowed: @escaping () -> Bool,
        promptAccessibility: @escaping () -> Void, promptRecording: @escaping () -> Void
    ) {
        self.accessibilityAllowed = accessibilityAllowed
        self.recordingAllowed = recordingAllowed
        self.promptAccessibility = promptAccessibility
        self.promptRecording = promptRecording
    }

    /// Returns true when all missing permissions have been requested. Accessibility prompts are asynchronous.
    func requestMissingAtStartup() -> Bool {
        if !accessibilityAllowed() {
            if !askedAccessibility { requestAccessibility() }
            return askedRecording || recordingAllowed()
        }
        if !askedRecording && !recordingAllowed() { requestScreenRecording() }
        return true
    }

    /// Also serves explicit menu retries, using the same native request as on startup.
    func requestAccessibility() {
        askedAccessibility = true
        promptAccessibility()
    }

    func requestScreenRecording() {
        askedRecording = true
        promptRecording()
    }
}
