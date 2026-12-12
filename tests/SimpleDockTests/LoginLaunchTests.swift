import Foundation
import ServiceManagement
import Testing

@testable import SimpleDock

/// Exercises menu registration changes without modifying the test account's login items.
@MainActor
struct LoginLaunchTests {
    private final class TestService: LoginItemService {
        enum Operation: Equatable {
            case register
            case unregister
        }

        enum RegistrationError: Error {
            case denied
        }

        var status: SMAppService.Status = .notRegistered
        var operations: [Operation] = []
        var registrationError: RegistrationError?

        func register() throws {
            operations.append(.register)
            if let registrationError { throw registrationError }
            status = .enabled
        }

        func unregister() throws {
            operations.append(.unregister)
            status = .notRegistered
        }
    }

    private func withDefaults(_ check: (UserDefaults) throws -> Void) throws {
        let suiteName = "SimpleDock.login-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try check(defaults)
    }

    @Test func reflectsSystemRegistrationThroughRelaunchAndAvoidsDuplicateWrites() throws {
        try withDefaults { defaults in
            let service = TestService()
            let firstLaunch = LoginLaunch(service: service, isPackagedApplication: true, defaults: defaults)
            #expect(firstLaunch.state == .off)

            try firstLaunch.applyDefaultIfNeeded()
            let relaunch = LoginLaunch(service: service, isPackagedApplication: true, defaults: defaults)
            #expect(relaunch.state == .on)
            try relaunch.applyDefaultIfNeeded()
            try relaunch.setEnabled(false)
            try relaunch.setEnabled(false)
            try firstLaunch.applyDefaultIfNeeded()

            #expect(service.operations == [.register, .unregister])
            #expect(firstLaunch.state == .off)
        }
    }

    @Test func preservesTheChoiceMadeInSystemSettings() throws {
        try withDefaults { defaults in
            let service = TestService()
            let firstLaunch = LoginLaunch(service: service, isPackagedApplication: true, defaults: defaults)
            try firstLaunch.applyDefaultIfNeeded()
            service.status = .notRegistered

            let relaunch = LoginLaunch(service: service, isPackagedApplication: true, defaults: defaults)
            try relaunch.applyDefaultIfNeeded()

            #expect(relaunch.state == .off)
            #expect(service.operations == [.register])
        }
    }

    @Test func approvalRequiredReflectsExternalConsentAndCanBeCancelled() throws {
        try withDefaults { defaults in
            let service = TestService()
            service.status = .requiresApproval
            let launch = LoginLaunch(service: service, isPackagedApplication: true, defaults: defaults)

            #expect(launch.state == .needsApproval)
            try launch.applyDefaultIfNeeded()
            #expect(service.operations.isEmpty)
            try launch.setEnabled(false)
            try launch.applyDefaultIfNeeded()
            #expect(service.operations == [.unregister])
            #expect(launch.state == .off)
        }
    }

    @Test func failedDefaultRegistrationCanRetry() throws {
        try withDefaults { defaults in
            let service = TestService()
            let launch = LoginLaunch(service: service, isPackagedApplication: true, defaults: defaults)
            service.registrationError = .denied

            #expect(throws: TestService.RegistrationError.denied) { try launch.applyDefaultIfNeeded() }
            #expect(launch.state == .off)

            service.registrationError = nil
            try launch.applyDefaultIfNeeded()
            #expect(launch.state == .on)
            #expect(service.operations == [.register, .register])
        }
    }

    @Test func packagedAppCanRegisterBeforeMacOSHasALoginItemRecord() throws {
        try withDefaults { defaults in
            let service = TestService()
            service.status = .notFound
            let executable = LoginLaunch(service: service, isPackagedApplication: false, defaults: defaults)
            #expect(executable.state == .unavailable)
            try executable.applyDefaultIfNeeded()
            #expect(throws: (any Error).self) { try executable.setEnabled(true) }
            #expect(service.operations.isEmpty)

            let launch = LoginLaunch(service: service, isPackagedApplication: true, defaults: defaults)
            #expect(launch.state == .off)
            try launch.applyDefaultIfNeeded()
            #expect(launch.state == .on)
            #expect(service.operations == [.register])
        }
    }
}
