"""隔離インスタンスの起動モードと状態復元の契約。"""

import importlib.util
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().with_name("sandbox-lifecycle.py")
SPEC = importlib.util.spec_from_file_location("sandbox_lifecycle", SCRIPT)
assert SPEC is not None and SPEC.loader is not None
LIFECYCLE = importlib.util.module_from_spec(SPEC)
with mock.patch("ctypes.CDLL"):
    SPEC.loader.exec_module(LIFECYCLE)


class SandboxLifecycleTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.state = Path(directory.name)
        self.app = self.state / ".sandbox" / "Orbe.app"
        self.plist = self.app / "Contents" / "Info.plist"
        self.plist.parent.mkdir(parents=True)

    def test_background_only_requires_an_affirmative_plist_value(self):
        for value, expected in (
            (True, True), ("1", True), (" TRUE\n", True), ("\tYeS ", True),
            (False, False), ("0", False), ("false", False), ("no", False),
            ("", False), ("unknown", False), (1, False),
        ):
            with self.subTest(value=value):
                self.plist.write_bytes(plistlib.dumps({"LSBackgroundOnly": value}, fmt=plistlib.FMT_BINARY))
                self.assertIs(LIFECYCLE.is_background_only(self.app), expected)

    def test_interactive_launch_ignores_saved_state(self):
        self.check_launch({})

    def test_background_launch_ignores_saved_state_without_activation(self):
        self.check_launch({"LSBackgroundOnly": True}, "-g")

    def check_launch(self, info, *options):
        self.plist.write_bytes(plistlib.dumps(info))
        log = str(self.state / "orbe.log")
        with mock.patch.object(LIFECYCLE, "run", side_effect=["session", "", "1234"]) as run:
            with mock.patch.object(LIFECYCLE, "coalition", side_effect=[42, 43]), mock.patch("os.kill"):
                self.assertEqual(LIFECYCLE.open_app(str(self.state), log), 1234)
        run.assert_any_call(
            "open", "-n", *options, "--stdout", log, "--stderr", log, str(self.app),
            "--args", "-ApplePersistenceIgnoreState", "YES",
        )
        self.assertEqual((self.state / ".sandbox" / "coalition").read_text(), "session 42")


class SandboxRunTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.scripts = self.root / "scripts"
        self.scripts.mkdir()
        self.launcher = shutil.copy(SCRIPT.with_name("sandbox-run.sh"), self.scripts)
        (self.scripts / "python3").symlink_to(sys.executable)
        self.launched = self.root / "launch.plist"
        (self.scripts / "sandbox-lifecycle.py").write_text(
            "from pathlib import Path\n"
            "import sys\n"
            "if sys.argv[1] == 'launch':\n"
            "    info = Path(sys.argv[2]) / '.sandbox/Orbe.app/Contents/Info.plist'\n"
            "    Path('launch.plist').write_bytes(info.read_bytes())\n"
            "    sys.exit(1)\n"
        )
        self.stub("codesign", "exit 0")
        self.app = self.root / "build/Orbe.app"
        binary = self.app / "Contents/MacOS/Orbe"
        binary.parent.mkdir(parents=True)
        binary.touch()
        binary.chmod(0o755)
        self.plist = self.app / "Contents/Info.plist"
        self.info = {
            "CFBundleIdentifier": "test.orbe",
            "CFBundleName": "Orbe",
            "CFBundleDisplayName": "Orbe",
            "SUFeedURL": "https://example.invalid/",
        }
        self.plist.write_bytes(plistlib.dumps(self.info))

    def stub(self, name, command):
        path = self.scripts / name
        path.write_text(f"#!/bin/sh\n{command}\n")
        path.chmod(0o755)

    def start(self, *args):
        return subprocess.run(
            ["bash", self.launcher, "start", *args],
            cwd=self.root, capture_output=True, text=True, timeout=10,
            env={"PATH": f"{self.scripts}:{os.defpath}", "TMPDIR": str(self.root)},
        )

    def test_start_accepts_both_modes_and_reaches_the_bundle_copy(self):
        self.stub("cp", 'echo "$@" >&2\nexit 42')
        for args in ([], ["--unattended"]):
            with self.subTest(args=args):
                result = self.start(*args)
                self.assertEqual(result.returncode, 42, result.stderr)
                self.assertIn(str(self.app), result.stderr)

    def test_start_rejects_invalid_arguments_before_launch(self):
        for args in (
            ["--unknown"], ["-u"], ["--seed"], ["--seed", "--unattended"],
            ["--unattended", "--unknown"], ["--unattended", "--seed"], [self.app, self.app],
        ):
            with self.subTest(args=args):
                result = self.start(*args)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertFalse(self.launched.exists())

    def test_start_rejects_missing_seed_directory_before_launch(self):
        missing = self.root / "missing"
        for args in ([], ["--unattended"]):
            with self.subTest(args=args):
                result = self.start(*args, "--seed", missing)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(str(missing), result.stderr)
                self.assertFalse(self.launched.exists())

    @unittest.skipUnless(sys.platform == "darwin", "macOS のバンドルコピーと PlistBuddy が必要")
    def test_unattended_start_sets_boolean_true_on_the_copy(self):
        info = self.info_at_launch("--unattended")
        self.assertIs(info.get("LSBackgroundOnly"), True)

    @unittest.skipUnless(sys.platform == "darwin", "macOS のバンドルコピーと PlistBuddy が必要")
    def test_interactive_start_removes_background_only_from_the_copy(self):
        self.info["LSBackgroundOnly"] = True
        self.plist.write_bytes(plistlib.dumps(self.info))
        info = self.info_at_launch()
        self.assertNotIn("LSBackgroundOnly", info)

    def info_at_launch(self, *args):
        result = self.start(*args)
        self.assertTrue(self.launched.is_file(), result.stderr)
        self.assertEqual(plistlib.loads(self.plist.read_bytes()), self.info)
        return plistlib.loads(self.launched.read_bytes())
