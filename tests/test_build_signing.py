"""Verify signing choices through the app build script."""

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


WORKSPACE = Path(__file__).resolve().parents[1]
LOCAL_FINGERPRINT = "A1" * 20
DEVELOPER_IDENTITY = "Developer ID Application: Fixture Team"


@unittest.skipUnless(sys.platform == "darwin", "Requires the macOS build tools")
class BuildSigningTests(unittest.TestCase):
    """Trace the signing command without requiring a certificate or a Swift build."""

    def setUp(self) -> None:
        """Copy the build inputs and record calls to a disposable signer."""
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.workspace = Path(scratch.name)
        for filename in ("tools/build-probe", "tools/build-paths.sh", "Resources/ProbeInfo.plist",
                         "Resources/simple-dock.icns"):
            destination = self.workspace / filename
            destination.parent.mkdir(exist_ok=True)
            shutil.copyfile(WORKSPACE / filename, destination)

        self.identity_file = self.workspace / "local" / "self-signing-identity"
        self.identity_file.parent.mkdir()
        self.recorded_arguments = self.workspace / "codesign-arguments"
        self.build_operations = self.workspace / "build-operations"
        self.commands = self.workspace / "commands"
        self.commands.mkdir()
        (self.commands / "SimpleDock").write_bytes(b"executable fixture")
        swift = self.commands / "swift"
        swift.write_text(
            "#!/bin/bash\n"
            "if [[ \"${@: -1}\" == --show-bin-path ]]; then\n"
            "    dirname \"$0\"\n"
            "fi\n",
            encoding="utf-8",
        )
        xcrun = self.commands / "xcrun"
        xcrun.write_text(
            "#!/bin/bash\n"
            "[[ \"$1\" == strip && \"$2\" == -S && -f \"$3\" ]] || exit 1\n"
            "printf 'strip\\n' >> \"$SIMPLEDOCK_TEST_BUILD_OPERATIONS\"\n",
            encoding="utf-8",
        )
        codesign = self.commands / "codesign"
        codesign.write_text(
            "#!/bin/bash\n"
            "if [[ \"$1\" == --force ]]; then\n"
            "    printf 'sign\\n' >> \"$SIMPLEDOCK_TEST_BUILD_OPERATIONS\"\n"
            "    printf '%s\\n' \"$@\" > \"$SIMPLEDOCK_TEST_SIGNING_ARGUMENTS\"\n"
            "fi\n",
            encoding="utf-8",
        )
        for command in (swift, xcrun, codesign):
            command.chmod(0o755)

    def run_build(
        self, configuration: str = "release", *, explicit_identity: str | None = None,
    ) -> subprocess.CompletedProcess[str]:
        """Build the fixture using the standard CLI and an optional identity override."""
        environment = os.environ.copy()
        original_path = environment["PATH"]
        environment["PATH"] = f"{self.commands}{os.pathsep}{original_path}"
        environment["SIMPLEDOCK_TEST_SIGNING_ARGUMENTS"] = str(self.recorded_arguments)
        environment["SIMPLEDOCK_TEST_BUILD_OPERATIONS"] = str(self.build_operations)
        environment.pop("SIMPLEDOCK_SIGNING_IDENTITY", None)
        if explicit_identity is not None:
            environment["SIMPLEDOCK_SIGNING_IDENTITY"] = explicit_identity
        return subprocess.run(
            ["/bin/bash", str(self.workspace / "tools" / "build-probe"), configuration],
            cwd=self.workspace,
            env=environment,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_clean_clone_uses_ad_hoc_signing(self) -> None:
        """Build without a local selection or development account."""
        result = self.run_build()
        self.assertEqual(result.returncode, 0, result.stderr)
        arguments = self.recorded_arguments.read_text(encoding="utf-8").splitlines()
        self.assertEqual(arguments[:-1], ["--force", "--sign", "-", "--options", "runtime"])

    def test_local_certificate_uses_no_apple_timestamp(self) -> None:
        """Select the pinned certificate for the normal release build."""
        self.identity_file.write_text(f"{LOCAL_FINGERPRINT}\n", encoding="utf-8")
        result = self.run_build()
        self.assertEqual(result.returncode, 0, result.stderr)
        arguments = self.recorded_arguments.read_text(encoding="utf-8").splitlines()
        self.assertEqual(
            arguments[:-1],
            ["--force", "--sign", LOCAL_FINGERPRINT, "--options", "runtime", "--timestamp=none"],
        )

    def test_release_strips_debug_symbols_before_signing(self) -> None:
        """Remove build paths before sealing the executable with its signature."""
        result = self.run_build()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.build_operations.read_text(encoding="utf-8").splitlines(), ["strip", "sign"])

    def test_explicit_identity_takes_precedence(self) -> None:
        """Allow an explicit Developer ID or ad hoc signature on a configured Mac."""
        self.identity_file.write_text(f"{LOCAL_FINGERPRINT}\n", encoding="utf-8")
        for identity, timestamp in ((DEVELOPER_IDENTITY, ["--timestamp"]), ("-", [])):
            with self.subTest(identity=identity):
                result = self.run_build(explicit_identity=identity)
                self.assertEqual(result.returncode, 0, result.stderr)
                arguments = self.recorded_arguments.read_text(encoding="utf-8").splitlines()
                self.assertEqual(
                    arguments[:-1], ["--force", "--sign", identity, "--options", "runtime", *timestamp],
                )

    def test_invalid_local_fingerprint_stops_the_build(self) -> None:
        """Reject a broken selection before a release can be signed ad hoc."""
        self.identity_file.write_text("invalid fingerprint\n", encoding="utf-8")
        result = self.run_build()
        self.assertEqual(result.returncode, 1)
        self.assertIn("Expected a 40-character signing certificate fingerprint", result.stderr)
        self.assertFalse(self.recorded_arguments.exists())

    def test_debug_uses_separate_ad_hoc_identity(self) -> None:
        """Keep local release credentials out of debug builds."""
        self.identity_file.write_text(f"{LOCAL_FINGERPRINT}\n", encoding="utf-8")
        result = self.run_build("debug", explicit_identity=DEVELOPER_IDENTITY)
        self.assertEqual(result.returncode, 0, result.stderr)
        arguments = self.recorded_arguments.read_text(encoding="utf-8").splitlines()
        self.assertEqual(arguments[:-1], ["--force", "--sign", "-"])
        self.assertEqual(Path(arguments[-1]).name, "SimpleDock-dev.app")
        self.assertEqual(self.build_operations.read_text(encoding="utf-8").splitlines(), ["sign"])
