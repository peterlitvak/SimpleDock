"""Verify bundle replacement, permission refresh, and postinstall launch."""

import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from uuid import uuid4


WORKSPACE = Path(__file__).resolve().parents[1]
INSTALLER = WORKSPACE / "tools" / "install_preview.swift"
PACKAGE_SCRIPTS = WORKSPACE / "Resources" / "Installer"
APP_METADATA = plistlib.loads((WORKSPACE / "Resources" / "ProbeInfo.plist").read_bytes())
APP_IDENTIFIER = APP_METADATA["CFBundleIdentifier"]
APP_NAME = APP_METADATA["CFBundleName"]
PREVIOUS_NAME = "simple-dock"
RELEASE_HASH = "a" * 40
PERMISSION_SERVICES = ["Accessibility", "ScreenCapture"]
CONSOLE_UID = "501"


def write_package_script(directory: Path, name: str, *, release_hash: str = RELEASE_HASH) -> Path:
    """Prepare a native Installer script or its metadata for a temporary installation."""
    substitutions = {
        "@APP_ID@": APP_IDENTIFIER,
        "@APP_NAME@": APP_NAME,
        "@PREVIOUS_NAME@": PREVIOUS_NAME,
        "@APP_HASH@": release_hash,
    }
    contents = (PACKAGE_SCRIPTS / name).read_text(encoding="utf-8")
    for token, value in substitutions.items():
        contents = contents.replace(token, value)
    script = directory / name
    script.write_text(contents, encoding="utf-8")
    return script


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swift"), "Requires Swift and AppKit")
class InstallerTests(unittest.TestCase):
    """Exercise the installation helper without touching any registered app."""

    def run_installer(
        self, installed: Path, staged: Path, backup: Path, *, destination: Path | None = None,
    ) -> subprocess.CompletedProcess[str]:
        """Run the native file move against an identity that is unique to this test."""
        return subprocess.run(
            ["swift", str(INSTALLER), f"local.simpledock.install-test.{uuid4()}",
             str(destination or installed), str(staged), str(installed), str(backup)],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_resets_both_native_services_twice_for_one_disposable_app(self) -> None:
        """Use tccutil for an isolated bundle ID in a signed-in desktop session."""
        if os.getuid() == 0 or Path("/dev/console").stat().st_uid != os.getuid():
            self.skipTest("The native permissions check requires a signed-in desktop user")
        # Launch Services can resolve a test app here, outside the system temporary directory.
        scratch_root = WORKSPACE / "local"
        scratch_root.mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=scratch_root) as directory:
            app = Path(directory) / "Consent Fixture.app"
            executable = app / "Contents" / "MacOS" / "fixture"
            executable.parent.mkdir(parents=True)
            shutil.copyfile("/usr/bin/true", executable)
            executable.chmod(0o755)
            identifier = f"local.simpledock.consent-test.{uuid4()}"
            metadata = {"CFBundleIdentifier": identifier, "CFBundleName": "Consent Fixture", "CFBundleVersion": "1",
                        "CFBundleExecutable": executable.name, "CFBundlePackageType": "APPL"}
            (app / "Contents" / "Info.plist").write_bytes(plistlib.dumps(metadata))
            subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(app)], check=True, capture_output=True)
            for installation in ("fresh", "repeat"):
                with self.subTest(installation=installation):
                    result = subprocess.run(
                        ["swift", str(INSTALLER), "--reset-installed-permissions", identifier, str(app)],
                        capture_output=True, text=True, check=False,
                    )
                    self.assertEqual(result.returncode, 0, result.stderr)
                    for service in PERMISSION_SERVICES:
                        self.assertIn(service, result.stdout + result.stderr)
            mismatch = subprocess.run(
                ["swift", str(INSTALLER), "--reset-installed-permissions", f"{identifier}.different", str(app)],
                capture_output=True, text=True, check=False,
            )
            self.assertNotEqual(mismatch.returncode, 0)
            self.assertNotIn("Successfully reset", mismatch.stdout)

    def test_replacement_preserves_previous_copy(self) -> None:
        """Keep the old contents separately after a successful replacement."""
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            installed, staged, backup = (root / name for name in ("active.app", "staged.app", "previous.backup"))
            installed.mkdir()
            staged.mkdir()
            (installed / "version").write_text("previous", encoding="utf-8")
            (staged / "version").write_text("new", encoding="utf-8")

            result = self.run_installer(installed, staged, backup)

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((installed / "version").read_text(encoding="utf-8"), "new")
            self.assertEqual((backup / "version").read_text(encoding="utf-8"), "previous")

    def test_rename_moves_the_old_path_to_backup(self) -> None:
        """Place the replacement at the new name and preserve the legacy application."""
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            installed = root / f"{PREVIOUS_NAME}.app"
            destination = root / f"{APP_NAME}.app"
            staged, backup = (root / name for name in ("staged.app", "previous.backup"))
            installed.mkdir()
            staged.mkdir()
            (installed / "version").write_text("previous", encoding="utf-8")
            (staged / "version").write_text("new", encoding="utf-8")

            result = self.run_installer(installed, staged, backup, destination=destination)

            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(installed.exists())
            self.assertEqual((destination / "version").read_text(encoding="utf-8"), "new")
            self.assertEqual((backup / "version").read_text(encoding="utf-8"), "previous")

    def test_failed_replacement_restores_previous_copy(self) -> None:
        """Restore the installed path when its replacement cannot be moved."""
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            installed = root / "active.app"
            backup = root / "previous.backup"
            installed.mkdir()
            (installed / "version").write_text("previous", encoding="utf-8")

            result = self.run_installer(installed, root / "missing.app", backup)

            self.assertNotEqual(result.returncode, 0)
            self.assertEqual((installed / "version").read_text(encoding="utf-8"), "previous")
            self.assertFalse(backup.exists())


@unittest.skipUnless(sys.platform == "darwin", "Requires macOS package utilities")
class PackagePreinstallTests(unittest.TestCase):
    """Check the native package script on a disposable target volume."""

    def setUp(self) -> None:
        """Prepare only the directories the package can use on the target."""
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.volume = self.root / "target"
        self.destination = self.volume / "Applications" / f"{APP_NAME}.app"
        self.legacy_bundle = self.destination.with_name(f"{PREVIOUS_NAME}.app")
        self.destination.parent.mkdir(parents=True)
        self.backups = self.volume / "Library" / "Application Support" / APP_NAME / "Backups"
        write_package_script(self.root, "bundle-settings")
        write_package_script(self.root, "preinstall")

    def run_script(self, name: str = "preinstall") -> subprocess.CompletedProcess[str]:
        """Supply the target volume as macOS Installer does."""
        return subprocess.run(
            ["/bin/bash", str(self.root / name), "fixture.pkg", "/Applications", str(self.volume)],
            capture_output=True,
            text=True,
            check=False,
        )

    def create_app(self, identifier: str, *, destination: Path | None = None) -> Path:
        """Write an existing bundle marker plus a user-created file to protect."""
        contents = (destination or self.destination) / "Contents"
        contents.mkdir(parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": identifier}))
        marker = contents / "local-customization.txt"
        marker.write_text("previous contents", encoding="utf-8")
        return marker

    def create_signed_replacement(self) -> str:
        """Sign a disposable application and return the hash used by postinstall."""
        contents = self.destination / "Contents"
        executable = contents / "MacOS" / APP_METADATA["CFBundleExecutable"]
        executable.parent.mkdir(parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps(APP_METADATA))
        shutil.copyfile("/usr/bin/true", executable)
        executable.chmod(0o755)
        subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", str(self.destination)], capture_output=True, check=True)
        details = subprocess.run(
            ["/usr/bin/codesign", "-dv", "--verbose=4", str(self.destination)],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, check=True,
        ).stdout
        return next(line.removeprefix("CDHash=") for line in details.splitlines() if line.startswith("CDHash="))

    def test_clean_install_needs_no_backup(self) -> None:
        """Let the native Installer lay down the bundle on a clean target."""
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.backups.exists())

    def test_upgrade_backs_up_existing_bundle_before_replacement(self) -> None:
        """Preserve the whole previous bundle, including files absent from the payload."""
        marker = self.create_app(APP_IDENTIFIER)
        result = self.run_script()

        self.assertEqual(result.returncode, 0, result.stderr)
        saved_markers = list(self.backups.glob(f"previous.*/{APP_NAME}.bundle-backup/Contents/local-customization.txt"))
        self.assertEqual(len(saved_markers), 1)
        self.assertEqual(saved_markers[0].read_text(encoding="utf-8"), marker.read_text(encoding="utf-8"))

    def test_upgrade_refuses_an_unrelated_bundle(self) -> None:
        """Protect a different app occupying the standard installation path."""
        marker = self.create_app("local.other.app")
        result = self.run_script()

        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(marker.read_text(encoding="utf-8"), "previous contents")
        self.assertFalse(self.backups.exists())

    def test_rename_retires_old_bundles_only_after_verification(self) -> None:
        """Preserve the previous bundle until the replacement has been verified."""
        marker = self.create_app(APP_IDENTIFIER, destination=self.legacy_bundle)
        before = self.run_script()
        self.assertEqual(before.returncode, 0, before.stderr)
        self.assertTrue(marker.exists())
        self.assertEqual(
            {backup.name for backup in self.backups.glob("previous.*/*.bundle-backup")},
            {f"{PREVIOUS_NAME}.bundle-backup"},
        )

        installed_hash = self.create_signed_replacement()
        write_package_script(self.root, "postinstall")
        self.assertEqual(self.run_script("postinstall").returncode, 0)
        self.assertTrue(marker.exists())

        write_package_script(self.root, "postinstall", release_hash=installed_hash)
        migrated = self.run_script("postinstall")
        self.assertEqual(migrated.returncode, 0, migrated.stderr)
        self.assertFalse(self.legacy_bundle.exists())
        self.assertTrue(self.destination.exists())
        saved_copies = set(self.backups.glob("previous.*/*.bundle-backup"))
        self.assertEqual(len(saved_copies), 2)
        self.assertEqual(self.run_script("postinstall").returncode, 0)
        self.assertEqual(set(self.backups.glob("previous.*/*.bundle-backup")), saved_copies)

    def test_rename_preserves_an_unrelated_app_with_the_previous_name(self) -> None:
        """Leave an unrelated bundle with the previous name in Applications."""
        marker = self.create_app("local.other.app", destination=self.legacy_bundle)
        installed_hash = self.create_signed_replacement()
        write_package_script(self.root, "postinstall", release_hash=installed_hash)
        result = self.run_script("postinstall")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(marker.exists())
        self.assertFalse(self.backups.exists())

    def run_upgrade_quit(self, scenario: str) -> subprocess.CompletedProcess[str]:
        """Trace the package's quit policy using a simulated running bundle and console user."""
        command = r"""
set -euo pipefail
source "$1"
scenario=$2
running=true
app_is_running() { [[ "$running" == true ]]; }
matches_app() { return 1; }
previous_app_identifier() {
    [[ "$scenario" != unrelated ]] && printf 'local.simpledock.previous\n'
}
test_uid=$3
console_user_id() { printf '%s\n' "$test_uid"; }
run_install_helper() {
    printf 'quit %s %s %s %s %s\n' "$1" "$2" "$3" "$4" "$5"
    if [[ "$scenario" != stays_open ]]; then running=false; fi
}
quit_running_app / "/Applications/$app_name.app" fixture-helper
"""
        return subprocess.run(
            ["/bin/bash", "-c", command, "package-test", str(self.root / "bundle-settings"), scenario, CONSOLE_UID],
            capture_output=True,
            text=True,
            check=False,
        )

    def test_upgrade_quits_the_verified_copy_with_its_previous_identifier(self) -> None:
        """Use the receipt-verified prior identity and exact bundle path to close the app."""
        result = self.run_upgrade_quit("verified")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [
            f"quit {CONSOLE_UID} fixture-helper --quit-installed-copy local.simpledock.previous /Applications/{APP_NAME}.app",
            f"Closed /Applications/{APP_NAME}.app for the upgrade.",
        ])

    def test_upgrade_does_not_continue_if_the_app_cannot_be_verified_or_quit(self) -> None:
        """Leave unrelated apps alone and stop the upgrade when the verified app stays open."""
        unrelated = self.run_upgrade_quit("unrelated")
        self.assertNotEqual(unrelated.returncode, 0)
        self.assertEqual(unrelated.stdout, "")

        stays_open = self.run_upgrade_quit("stays_open")
        self.assertNotEqual(stays_open.returncode, 0)
        self.assertTrue(stays_open.stdout.startswith(f"quit {CONSOLE_UID} "))


@unittest.skipUnless(sys.platform == "darwin", "Requires macOS package utilities")
class PackagePostinstallTests(unittest.TestCase):
    """Exercise postinstall without changing host permissions or opening the installed app."""

    def setUp(self) -> None:
        """Create a private state directory and the script template used by pkgbuild."""
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        write_package_script(self.root, "bundle-settings")
        self.script = write_package_script(self.root, "postinstall")

    def test_release_bundle_identifier_is_stable(self) -> None:
        """Keep the production identity independent of version, signing, and the display name."""
        self.assertEqual(APP_IDENTIFIER, "local.simpledock.SimpleDock")

    def test_finds_only_a_verified_retired_bundle_for_cleanup(self) -> None:
        """A renamed backup must pass the earlier package identity check before it is used."""
        backups = self.root / "Backups"
        verified = backups / "previous.verified" / f"{APP_NAME}.bundle-backup"
        verified.mkdir(parents=True)
        (backups / "previous.unrelated" / f"{APP_NAME}.bundle-backup").mkdir(parents=True)
        command = r"""
source "$1"
verified=$3
previous_app_identifier() { [[ "$1" == / && "$2" == "$verified" ]]; }
retired_bundle_for_reset "$2"
"""
        result = subprocess.run(
            ["/bin/bash", "-c", command, "package-test", str(self.script), str(backups), str(verified)],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), [str(verified)])

    def run_install_actions(
        self, *, volume: str = "/", failure: str = "", migrated: bool = False,
    ) -> subprocess.CompletedProcess[str]:
        """Run the real postinstall order with test doubles at the OS and privileged boundaries."""
        command = r"""
source "$1"
test_uid=$2
failure=$3
migrated=$5
verify_installed_app() {
    printf 'verify %s\n' "$1"
    [[ "$failure" != verification ]]
}
console_user_id() { [[ "$failure" != session ]] && printf '%s\n' "$test_uid"; }
retire_legacy_bundles() { printf 'retire\n'; [[ "$failure" != retirement ]]; }
retired_bundle_for_reset() { [[ "$migrated" == true ]] && printf '/backup/SimpleDock.bundle-backup\n'; }
app_identifier() { printf 'local.simpledock.previous\n'; }
run_install_helper() {
    printf '%s %s %s %s\n' "$3" "$1" "$4" "$5"
    [[ "$failure" != "$3" ]]
}
run_as_console_user() {
    printf 'launch'
    printf ' %s' "$@"
    printf '\n'
    [[ "$failure" != launch ]]
}
main fixture.pkg /Applications "$4"
"""
        return subprocess.run(
            ["/bin/bash", "-c", command, "package-test", str(self.script), CONSOLE_UID, failure, volume,
             str(migrated).lower()], capture_output=True, text=True, check=False,
        )

    def test_fresh_install_and_identical_reinstall_reset_before_each_launch(self) -> None:
        """Every install refreshes the verified app for the GUI user and launches it normally."""
        app = f"/Applications/{APP_NAME}.app"
        for installation in ("fresh", "repeat"):
            with self.subTest(installation=installation):
                result = self.run_install_actions()
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.splitlines(), [
                    f"verify {app}", "retire",
                    f"--reset-installed-permissions {CONSOLE_UID} {APP_IDENTIFIER} {app}",
                    f"launch {CONSOLE_UID} /usr/bin/open -g -a {app}",
                ])

    def test_migration_cleans_retired_identity_before_registering_the_current_copy(self) -> None:
        """The last registered identity before launch must be the installed app."""
        result = self.run_install_actions(migrated=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines()[2:4], [
            f"--reset-retired-permissions {CONSOLE_UID} local.simpledock.previous /backup/SimpleDock.bundle-backup",
            f"--reset-installed-permissions {CONSOLE_UID} {APP_IDENTIFIER} /Applications/{APP_NAME}.app",
        ])

    def test_skips_opening_on_ineligible_targets_or_incomplete_cleanup(self) -> None:
        """Avoid launching the app with incomplete permission resets or in another user's session."""
        scenarios = [
            ("verification", "/", 0), ("retirement", "/", 1), ("session", "/", 0), ("", str(self.root), 0),
            ("--reset-installed-permissions", "/", 1), ("--reset-retired-permissions", "/", 1),
        ]
        for failure, volume, expected_exit in scenarios:
            with self.subTest(failure=failure, volume=volume):
                result = self.run_install_actions(volume=volume, failure=failure, migrated=True)
                self.assertEqual(result.returncode, expected_exit, result.stderr)
                self.assertNotIn("launch ", result.stdout)
                if failure in {"verification", "retirement", "session"} or volume != "/":
                    self.assertNotIn("--reset-", result.stdout)

    def test_launch_failure_keeps_the_install_successful(self) -> None:
        """Provide the Applications fallback if Launch Services declines the request."""
        result = self.run_install_actions(failure="launch")
        self.assertEqual(result.returncode, 0)
        self.assertIn("Open it from Applications.", result.stderr)

    def test_upgrade_restores_opacity_only_when_the_new_domain_has_no_value(self) -> None:
        """Bring forward a valid setting while respecting choices in the new app domain."""
        earlier_domain = "local.simpledock.previous"
        (self.root / "previous-preferences").write_text(f"{earlier_domain}\n", encoding="utf-8")
        command = r"""
source "$1"
saved=$2
current=$3
run_as_console_user() {
    case "$3:$4" in
        "read:$identifier") [[ "$current" == set ]] ;;
        read:*) printf '%s\n' "$saved" ;;
        write:*) printf '%s\n' "$@" ;;
    esac
}
restore_previous_opacity 501
"""
        for saved, current, expected in [("0", "missing", "0"), ("97", "missing", "97"),
                                         ("101", "missing", ""), ("97", "set", "")]:
            with self.subTest(saved=saved, current=current):
                result = subprocess.run(
                    ["/bin/bash", "-c", command, "package-test", str(self.script), saved, current],
                    capture_output=True, text=True, check=False,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                call = [CONSOLE_UID, "/usr/bin/defaults", "write", APP_IDENTIFIER,
                        "largePreviewOpacityPercentage", "-int", expected] if expected else []
                self.assertEqual(result.stdout.splitlines(), call)
