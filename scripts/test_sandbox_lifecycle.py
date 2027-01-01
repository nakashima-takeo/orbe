"""隔離インスタンスの起動モードと状態復元の契約。"""

import importlib.util
import json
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
sys.path.insert(0, str(SCRIPT.parent))
SWAP = importlib.import_module("swap-app")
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
                self.assertIs(SWAP.is_background_only(self.app), expected)

    def test_interactive_launch_ignores_saved_state(self):
        self.check_launch({})

    def test_background_launch_ignores_saved_state_without_activation(self):
        self.check_launch({"LSBackgroundOnly": True}, "-g")

    def check_launch(self, info, *options):
        self.plist.write_bytes(plistlib.dumps(info))
        log = str(self.state / "orbe.log")
        with (
            mock.patch.object(LIFECYCLE, "run") as run,
            mock.patch.object(LIFECYCLE, "boot_session", return_value="session"),
            mock.patch.object(LIFECYCLE, "running", side_effect=[None, 1234]),
            mock.patch.object(LIFECYCLE, "coalition", side_effect=[42, 43]),
        ):
            self.assertEqual(LIFECYCLE.open_app(str(self.state), log), 1234)
        run.assert_called_once_with(
            "open", "-n", *options, "--stdout", log, "--stderr", log, str(self.app),
            "--args", "-ApplePersistenceIgnoreState", "YES",
        )
        self.assertEqual((self.state / ".sandbox" / "Orbe-coalitions").read_text(), "session 42\n")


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
            "import json, os, sys\n"
            "command, state, *rest = sys.argv[1:]\n"
            "apps = {'launch': Path(state) / '.sandbox/Orbe.app', 'swap': Path(*rest)}\n"
            "if app := apps.get(command):\n"
            "    Path('launch.plist').write_bytes((app / 'Contents/Info.plist').read_bytes())\n"
            "    Path('launch.conf').write_bytes((app / 'Contents/Resources/orbe-defaults.conf').read_bytes())\n"
            "    Path('launch.json').write_text(json.dumps(dict(os.environ)))\n"
            "    sys.exit(1)\n"
        )
        self.stub("codesign", "exit 0")
        # state dir を、テストの後に消えるフォルダーの中に作る。macOS の mktemp は、TMPDIR より OS の一時フォルダーを優先する。
        self.stub("mktemp", f'exec /usr/bin/mktemp -d "{self.root}/tmp.XXXXXX"')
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
        self.defaults = self.app / "Contents/Resources/orbe-defaults.conf"
        self.defaults.parent.mkdir()
        self.defaults.write_text("font-size = 12\n")
        self.env = {
            "PATH": f"{self.scripts}:{os.defpath}:/caller's own/bin",
            "ZDOTDIR": "/caller/zdotdir", "SHELL": "/caller/shell",
        }

    def stub(self, name, command):
        path = self.scripts / name
        path.write_text(f"#!/bin/sh\n{command}\n")
        path.chmod(0o755)

    def start(self, *args):
        return self.sandbox_run("start", *args)

    def sandbox_run(self, *args):
        return subprocess.run(
            ["bash", self.launcher, *args],
            cwd=self.root, capture_output=True, text=True, timeout=30, env=self.env,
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

    @unittest.skipUnless(sys.platform == "darwin", "macOS のバンドルコピーと PlistBuddy が必要")
    def test_unattended_shell_reads_and_writes_only_the_state_directory(self):
        home = self.root / "home"
        home.mkdir()
        for name in (".zshenv", ".zprofile", ".zshrc", ".zlogin"):
            (home / name).write_text("echo user settings\nHISTFILE=~/.zsh_history\n")
        shell = self.info_at_launch("--unattended")["LSEnvironment"]
        self.assertEqual(self.defaults_at_launch(), "font-size = 12\ncommand = /bin/zsh\n")

        for options in (["-l", "-i"], ["-l"], ["-i"]):
            with self.subTest(options=options):
                printed = subprocess.run(
                    [shell["SHELL"], *options, "-c", 'print -s marker; print -r -- "$PATH"'],
                    capture_output=True, text=True, timeout=30, env={**shell, "HOME": str(home)},
                ).stdout
                self.assertEqual(printed, f"{self.env['PATH']}\n")
        history = Path(shell["ORBE_STATE_DIR"]) / ".sandbox/zdotdir/.zsh_history"
        self.assertEqual(history.read_text(), "marker\n" * 2)
        self.assertFalse((home / ".zsh_history").exists())

    @unittest.skipUnless(sys.platform == "darwin", "macOS のバンドルコピーと PlistBuddy が必要")
    def test_unattended_launch_drops_the_shell_of_the_caller(self):
        self.env |= {"ORBE_BUNDLE_ID": "dev.orbe.app", "ORBE_USER_ZDOTDIR": "/caller/zdotdir"}
        state = self.info_at_launch("--unattended")["LSEnvironment"]["ORBE_STATE_DIR"]
        launch_environment = self.root / "launch.json"
        self.assertTrue(json.loads(launch_environment.read_text()).keys().isdisjoint({"ZDOTDIR", "SHELL"}))
        launch_environment.unlink()
        self.sandbox_run("reopen", state)
        self.assertTrue(json.loads(launch_environment.read_text()).keys().isdisjoint({"ZDOTDIR", "SHELL"}))

    @unittest.skipUnless(sys.platform == "darwin", "macOS のバンドルコピーと PlistBuddy が必要")
    def test_interactive_start_keeps_the_shell_of_the_user(self):
        self.assertEqual(list(self.info_at_launch()["LSEnvironment"]), ["ORBE_STATE_DIR"])
        self.assertEqual(self.defaults_at_launch(), "font-size = 12\n")
        launch_environment = json.loads((self.root / "launch.json").read_text())
        self.assertEqual(launch_environment["ZDOTDIR"], "/caller/zdotdir")
        self.assertEqual(launch_environment["SHELL"], "/caller/shell")

    @unittest.skipUnless(sys.platform == "darwin", "macOS のバンドルコピーと PlistBuddy が必要")
    def test_swap_keeps_the_launch_mode_of_the_running_copy(self):
        for running, new in (({"LSBackgroundOnly": True}, {}), ({}, {"LSBackgroundOnly": True})):
            with self.subTest(running=running):
                state = self.root / "state"
                copy = state / ".sandbox/Orbe.app/Contents/Info.plist"
                copy.parent.mkdir(parents=True, exist_ok=True)
                copy.write_bytes(plistlib.dumps({"LSEnvironment": {"ORBE_STATE_DIR": str(state)}, **running}))
                self.plist.write_bytes(plistlib.dumps({**self.info, **new}))

                result = self.sandbox_run("swap", state, self.app)

                self.assertEqual(result.returncode, 1, result.stderr)
                info = plistlib.loads(self.launched.read_bytes())
                isolated = {
                    "ZDOTDIR": f"{state}/.sandbox/zdotdir", "SHELL": "/bin/zsh", "PATH": self.env["PATH"],
                } if running else {}
                self.assertEqual(info["LSEnvironment"], {"ORBE_STATE_DIR": str(state), **isolated})
                self.assertEqual("command = /bin/zsh" in self.defaults_at_launch(), bool(running))
                self.assertIs(info.get("LSBackgroundOnly"), running.get("LSBackgroundOnly"))

    def defaults_at_launch(self):
        self.assertEqual(self.defaults.read_text(), "font-size = 12\n")
        return (self.root / "launch.conf").read_text()

    def info_at_launch(self, *args):
        result = self.start(*args)
        self.assertTrue(self.launched.is_file(), result.stderr)
        self.assertEqual(plistlib.loads(self.plist.read_bytes()), self.info)
        return plistlib.loads(self.launched.read_bytes())
