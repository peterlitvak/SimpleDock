import AppKit
import CoreServices
import Foundation

struct InstallationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Quits preview copies using the same Dock integration before changing the installed bundle.
func quitPreviewCopies(identifier: String) throws {
    let copies = [identifier, identifier + ".dev"].flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
        .filter { !$0.isTerminated }
    try quit(copies)
}

/// Registers the exact signed bundle in this user's session and clears its decisions through tccutil.
func resetPermissions(identifier: String, at bundle: URL, retired: Bool) throws {
    guard getuid() != 0, !identifier.isEmpty, Bundle(url: bundle)?.bundleIdentifier == identifier else {
        throw InstallationError(message: "Permission reset requires the desktop user and the matching app bundle.")
    }
    let status = LSRegisterURL(bundle as CFURL, true)
    guard status == noErr else {
        throw InstallationError(message: "Launch Services could not register \(bundle.lastPathComponent) (\(status)).")
    }
    let path = bundle.resolvingSymlinksInPath().standardizedFileURL.path
    let deadline = Date().addingTimeInterval(3)
    while !NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier).contains(where: {
        $0.resolvingSymlinksInPath().standardizedFileURL.path == path
    }) {
        guard Date() < deadline else { throw InstallationError(message: "The registered app is unavailable at \(path).") }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }

    var services = ["Accessibility", "ScreenCapture"]
    if retired, #available(macOS 14.2, *) { services.append("AudioCapture") }
    var failures: [String] = []
    for service in services {
        let reset = Process()
        reset.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        reset.arguments = ["reset", service, identifier]
        try reset.run()
        reset.waitUntilExit()
        if reset.terminationStatus != 0 { failures.append(service) }
    }
    if !failures.isEmpty {
        throw InstallationError(message: "Could not reset \(failures.joined(separator: ", ")) for \(identifier).")
    }
}

/// Quits only the bundle verified by the package's preinstall hook.
func quitInstalledCopy(identifier: String, at bundle: URL) throws {
    let path = bundle.resolvingSymlinksInPath().standardizedFileURL.path
    let copies = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).filter {
        !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == path
    }
    try quit(copies)
}

/// Waits for the apps to finish quitting before their bundles can be replaced.
private func quit(_ copies: [NSRunningApplication]) throws {
    for app in copies { _ = app.terminate() }

    let deadline = Date().addingTimeInterval(5)
    while copies.contains(where: { !$0.isTerminated }) {
        if Date() >= deadline { throw InstallationError(message: "Quit the running SimpleDock copy and retry the installation.") }
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
}

/// Replaces a validated app bundle and restores it if the new bundle cannot be moved into place.
func install(staged: URL, at destination: URL, replacing previous: URL, backup: URL?) throws {
    let files = FileManager.default
    if let backup { try files.moveItem(at: previous, to: backup) }
    do {
        try files.moveItem(at: staged, to: destination)
    } catch {
        if let backup {
            do { try files.moveItem(at: backup, to: previous) }
            catch { throw InstallationError(message: "Could not restore the previous copy. It is preserved at \(backup.path).") }
        }
        throw error
    }
}

do {
    let arguments = CommandLine.arguments
    if arguments.count == 4 {
        let bundle = URL(fileURLWithPath: arguments[3], isDirectory: true)
        switch arguments[1] {
        case "--quit-installed-copy": try quitInstalledCopy(identifier: arguments[2], at: bundle)
        case "--reset-installed-permissions", "--reset-retired-permissions":
            try resetPermissions(identifier: arguments[2], at: bundle, retired: arguments[1] == "--reset-retired-permissions")
        default: exit(2)
        }
        exit(0)
    }

    guard arguments.count == 6 else { exit(2) }
    let identifier = arguments[1]
    let destination = URL(fileURLWithPath: arguments[2], isDirectory: true)
    let staged = arguments[3]
    let previous = arguments[4]
    let backupPath = arguments[5]
    try quitPreviewCopies(identifier: identifier)
    if !staged.isEmpty {
        let previousBundle = previous.isEmpty ? destination : URL(fileURLWithPath: previous, isDirectory: true)
        let backup = backupPath.isEmpty ? nil : URL(fileURLWithPath: backupPath, isDirectory: true)
        try install(staged: URL(fileURLWithPath: staged, isDirectory: true), at: destination, replacing: previousBundle, backup: backup)
    }
} catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
