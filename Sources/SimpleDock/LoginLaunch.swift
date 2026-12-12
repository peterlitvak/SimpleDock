import Foundation
import ServiceManagement

/// The system service behind the app's per-user login item.
@MainActor
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

/// Uses macOS registration as the setting and records whether the first-launch default has been applied.
@MainActor
struct LoginLaunch {
    enum State: Equatable {
        case off
        case on
        case needsApproval
        case unavailable
    }

    private enum RegistrationError: LocalizedError {
        case unavailable

        var errorDescription: String? {
            "Open SimpleDock.app from Applications to change its login setting."
        }
    }

    private static let configuredKey = "loginLaunchConfigured"
    private let service: any LoginItemService
    private let isPackagedApplication: Bool
    private let defaults: UserDefaults

    init(service: any LoginItemService, isPackagedApplication: Bool, defaults: UserDefaults) {
        self.service = service
        self.isPackagedApplication = isPackagedApplication
        self.defaults = defaults
    }

    /// Returns the current system state, including changes made in System Settings.
    var state: State {
        guard isPackagedApplication else { return .unavailable }
        return switch service.status {
        // On a clean install, macOS can report that no login service record exists yet.
        case .notRegistered, .notFound: .off
        case .enabled: .on
        case .requiresApproval: .needsApproval
        @unknown default: .unavailable
        }
    }

    /// Registers the app on its first launch with the default, then defers to the user's system setting.
    func applyDefaultIfNeeded() throws {
        guard isPackagedApplication, !defaults.bool(forKey: Self.configuredKey) else { return }
        try setEnabled(true)
    }

    /// Applies the requested setting and records that the default has been handled.
    func setEnabled(_ enabled: Bool) throws {
        switch (enabled, state) {
        case (true, .off): try service.register()
        case (false, .on), (false, .needsApproval): try service.unregister()
        case (_, .unavailable): throw RegistrationError.unavailable
        default: break
        }
        defaults.set(true, forKey: Self.configuredKey)
    }

    /// Opens the native settings where the user can review or approve the registration.
    func reviewInSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
