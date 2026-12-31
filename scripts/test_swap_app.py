#!/usr/bin/env python3
"""scripts/swap-app.py の、入れ替えの順序・失敗したときの後始末・実行元からの切り離しと、隔離インスタンスの片付けとの排他の契約テスト。"""

import fcntl
import importlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import socket
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

SCRIPTS = Path(__file__).resolve().parent
LIFECYCLE_PATH = SCRIPTS / "sandbox-lifecycle.py"
sys.path.insert(0, str(SCRIPTS))
SWAP = importlib.import_module("swap-app")

BUNDLE_ID = "dev.orbe.test"
TIMEOUT_SEC = 30
FRONT = f"""
import importlib, json, signal, sys
signal.alarm({TIMEOUT_SEC})
signal.signal(signal.SIGINT, signal.default_int_handler)
swap = importlib.import_module("swap-app")
vars(swap).update(json.loads(sys.argv[1]))
swap.main(*sys.argv[2:])
"""


class FakeOrbe:
    def __init__(self, state_dir: Path, listens: bool = True) -> None:
        self.connection = None
        self.lock = os.open(state_dir / "instance.lock", os.O_RDWR | os.O_CREAT)
        fcntl.flock(self.lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        self.listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.listener.settimeout(TIMEOUT_SEC)
        if listens:
            self.listener.bind(str(state_dir / "control.sock"))
            self.listener.listen()

    def receive(self) -> dict:
        """応答するかを確かめる要求には答え、その次の要求を返す。"""
        while True:
            self.connection, _ = self.listener.accept()
            with self.connection.makefile("rb") as stream:
                self.request = json.loads(stream.readline())
            if self.request["method"] != "list_workspaces":
                return self.request
            self.respond(result={"workspaces": []})

    def respond(self, **body) -> None:
        response = {"jsonrpc": "2.0", "id": self.request["id"], **body}
        self.connection.sendall((json.dumps(response) + "\n").encode())
        self.connection.close()

    def disconnect(self) -> None:
        self.connection.close()

    def quit(self) -> None:
        self.listener.close()
        if self.connection is not None:
            self.connection.close()
        if self.lock is not None:
            os.close(self.lock)
            self.lock = None


class IdentityTests(unittest.TestCase):
    def test_state_dir_without_isolation_follows_bundle_id(self) -> None:
        with tempfile.TemporaryDirectory() as home:
            contents = Path(home, "Orbe.app", "Contents")
            contents.mkdir(parents=True)
            (contents / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": BUNDLE_ID}))

            with mock.patch.dict(os.environ, {"HOME": home}):
                identity = SWAP.identity(str(contents.parent))

        self.assertEqual(identity, (BUNDLE_ID, f"{home}/Library/Application Support/{BUNDLE_ID}"))


@unittest.skipUnless(sys.platform == "darwin", "2 つのフォルダーの名前の交換は macOS にしか無い")
class SwapTests(unittest.TestCase):
    def setUp(self) -> None:
        self.state_dir = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.state_dir)
        self.addCleanup(self.wait_for_detached)
        self.apps = self.state_dir / "apps"
        self.apps.mkdir()
        self.new = self.make_app("New.app", "new")
        self.target = self.make_app("Live.app", "old")
        self.staged = self.apps / ".Live.app.swap"
        self.opened = self.state_dir / "opened"

    def make_app(self, name: str, version: str, bundle_id: str = BUNDLE_ID, state_dir=None, **extra) -> Path:
        contents = self.apps / name / "Contents"
        contents.mkdir(parents=True)
        info = {
            "CFBundleIdentifier": bundle_id,
            "LSEnvironment": {"ORBE_STATE_DIR": str(state_dir or self.state_dir)},
            **extra,
        }
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        (contents / "version").write_text(version)
        return contents.parent

    def run_orbe(self, listens: bool = True) -> FakeOrbe:
        orbe = FakeOrbe(self.state_dir, listens)
        self.addCleanup(orbe.quit)
        return orbe

    def start(self, open_status: int = 0, **limits) -> subprocess.Popen:
        opener = self.state_dir / "open"
        opener.write_text(
            f'#!/bin/sh\necho "$(cat "$1/Contents/version")${{ORBE_STATE_DIR-}}" >>"{self.opened}"\nexit {open_status}\n'
        )
        opener.chmod(0o755)
        settings = json.dumps({"OPEN": [str(opener)], **limits})
        front = subprocess.Popen(
            [sys.executable, "-B", "-c", FRONT, settings, str(self.new), str(self.target)],
            cwd=SCRIPTS,
            env={**os.environ, "ORBE_STATE_DIR": "/実行元の state"},
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            start_new_session=True,
        )
        self.addCleanup(front.stdout.close)
        self.addCleanup(self.kill, front)
        return front

    def kill(self, front: subprocess.Popen) -> None:
        if front.poll() is None:
            os.killpg(front.pid, signal.SIGKILL)
            front.wait(timeout=TIMEOUT_SEC)

    def finish(self, front: subprocess.Popen) -> str:
        output, _ = front.communicate(timeout=TIMEOUT_SEC)
        return output

    def wait_for_detached(self) -> None:
        if (self.state_dir / "swap.log").exists():
            self.finish_detached()

    def finish_detached(self) -> str:
        limit = time.monotonic() + TIMEOUT_SEC
        with open(self.state_dir / "swap.log") as log:
            while True:
                try:
                    fcntl.flock(log, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    return log.read()
                except BlockingIOError:
                    self.assertLess(time.monotonic(), limit, "入れ替えが終わらない")
                    time.sleep(0.05)

    def set_immutable(self, path: Path) -> None:
        inode = path.stat().st_ino
        os.chflags(path, stat.UF_IMMUTABLE)

        def restore() -> None:
            for found in [self.state_dir, *self.state_dir.rglob("*")]:
                if found.lstat().st_ino == inode:
                    os.chflags(found, 0)

        self.addCleanup(restore)

    def version(self) -> str:
        return (self.target / "Contents" / "version").read_text()

    def opened_versions(self) -> list:
        return self.opened.read_text().splitlines() if self.opened.exists() else []

    def assert_replaced(self) -> None:
        self.assertEqual(self.version(), "new")
        self.assertEqual(self.opened_versions(), ["new"])
        self.assertFalse(self.staged.exists())

    def assert_untouched(self) -> None:
        self.assertEqual(self.version(), "old")
        self.assertEqual(self.opened_versions(), [])
        self.assertFalse(self.staged.exists())

    def test_running_app_is_replaced_and_reopened(self) -> None:
        orbe = self.run_orbe()
        front = self.start()

        request = orbe.receive()

        self.assertEqual((request["method"], request["params"]), ("quit_for_update", {}))
        self.assertTrue(self.staged.exists(), "終了を頼む前に、コピーが済んでいる")
        orbe.respond(result={"accepted": True})
        time.sleep(0.5)
        self.assertEqual(self.version(), "old", "Orbe が終わるまでは入れ替えない")
        orbe.quit()
        while front.poll() is None:
            self.assertTrue((self.target / "Contents" / "version").exists())
        output = self.finish(front)
        self.assertEqual(front.returncode, 0, output)
        self.assert_replaced()
        self.assertEqual((self.state_dir / "swap.log").read_text(), output)

    def test_stopped_app_is_replaced_and_opened(self) -> None:
        FakeOrbe(self.state_dir).quit()

        front = self.start()

        output = self.finish(front)
        self.assertEqual(front.returncode, 0, output)
        self.assert_replaced()

    def test_launch_follows_the_mode_of_the_app_and_ignores_saved_state(self) -> None:
        for mode, options in (({}, []), ({"LSBackgroundOnly": True}, ["-g"])):
            with self.subTest(mode):
                shutil.rmtree(self.new)
                self.new = self.make_app("New.app", "new", **mode)

                front = self.start(OPEN=["/bin/sh", "-c", 'printf "open: %s\\n" "$*"', "open"])

                output = self.finish(front)
                self.assertEqual(front.returncode, 0, output)
                command = [*options, str(self.target), "--args", "-ApplePersistenceIgnoreState", "YES"]
                self.assertIn(f"open: {' '.join(command)}\n", output)

    def test_missing_target_is_installed(self) -> None:
        shutil.rmtree(self.target)

        front = self.start()

        output = self.finish(front)
        self.assertEqual(front.returncode, 0, output)
        self.assert_replaced()

    def test_leftover_of_interrupted_run_is_discarded(self) -> None:
        self.staged.mkdir()

        front = self.start()

        output = self.finish(front)
        self.assertEqual(front.returncode, 0, output)
        self.assert_replaced()

    def test_different_identity_stops_before_touching_anything(self) -> None:
        for different in ({"bundle_id": "dev.orbe.other"}, {"state_dir": "/別の state"}):
            with self.subTest(different):
                shutil.rmtree(self.target)
                self.target = self.make_app("Live.app", "old", **different)

                front = self.start()

                self.assertIn("違います", self.finish(front))
                self.assertEqual(front.returncode, 1)
                self.assert_untouched()

    def test_copy_failure_stops_before_asking_to_quit(self) -> None:
        orbe = self.run_orbe()
        (self.new / "Contents" / "version").chmod(0)

        front = self.start()

        self.assertIn("コピーできません", self.finish(front))
        self.assertEqual(front.returncode, 1)
        self.assert_untouched()
        orbe.listener.setblocking(False)
        with self.assertRaises(BlockingIOError):
            orbe.receive()

    def test_refused_quit_leaves_app_untouched(self) -> None:
        for answer, message in (
            ({"result": {"accepted": False}}, "取り消された"),
            ({"error": {"code": -32601, "message": "method not found"}}, "対応していません"),
            ({"error": {"code": -32000, "message": "no window"}}, "no window"),
        ):
            with self.subTest(message):
                (self.state_dir / "control.sock").unlink(missing_ok=True)
                orbe = self.run_orbe()
                front = self.start()
                orbe.receive()

                orbe.respond(**answer)

                self.assertIn(message, self.finish(front))
                self.assertEqual(front.returncode, 1)
                self.assert_untouched()
                orbe.quit()

    def test_disconnected_request_is_sent_again(self) -> None:
        orbe = self.run_orbe()
        front = self.start()
        orbe.receive()

        orbe.disconnect()

        orbe.receive()
        orbe.respond(result={"accepted": True})
        orbe.quit()
        output = self.finish(front)
        self.assertEqual(front.returncode, 0, output)
        self.assert_replaced()

    def test_time_to_answer_the_confirmation_is_not_limited(self) -> None:
        orbe = self.run_orbe()
        front = self.start(REQUEST_LIMIT_SEC=2)
        orbe.receive()
        time.sleep(2.5)

        orbe.disconnect()

        orbe.receive()
        orbe.respond(result={"accepted": True})
        orbe.quit()
        output = self.finish(front)
        self.assertEqual(front.returncode, 0, output)
        self.assert_replaced()

    def test_app_quitting_without_answer_is_replaced(self) -> None:
        orbe = self.run_orbe()
        front = self.start()
        orbe.receive()

        orbe.quit()
        orbe.disconnect()

        output = self.finish(front)
        self.assertEqual(front.returncode, 0, output)
        self.assert_replaced()

    def test_app_that_does_not_respond_is_left_untouched(self) -> None:
        for listens in (False, True):
            with self.subTest(listens=listens):
                orbe = self.run_orbe(listens)

                front = self.start(REQUEST_LIMIT_SEC=0.5)

                self.assertIn("終了を頼めませんでした", self.finish(front))
                self.assertEqual(front.returncode, 1)
                self.assert_untouched()
                orbe.quit()

    def test_app_that_does_not_exit_is_left_untouched(self) -> None:
        orbe = self.run_orbe()
        front = self.start(EXIT_LIMIT_SEC=0.5)
        orbe.receive()

        orbe.respond(result={"accepted": True})

        self.assertIn("終わらなかった", self.finish(front))
        self.assertEqual(front.returncode, 1)
        self.assert_untouched()

    def test_exchange_failure_reopens_previous_app(self) -> None:
        orbe = self.run_orbe()
        front = self.start()
        orbe.receive()
        self.set_immutable(self.target)

        orbe.respond(result={"accepted": True})
        orbe.quit()

        self.assertIn("前の版を開き直しました", self.finish(front))
        self.assertEqual(front.returncode, 1)
        self.assertEqual(self.version(), "old")
        self.assertEqual(self.opened_versions(), ["old"])
        self.assertFalse(self.staged.exists())

    def test_open_failure_is_reported_and_keeps_previous_app(self) -> None:
        front = self.start(open_status=1)

        self.assertIn(f"前の版は {self.staged} に残しています", self.finish(front))
        self.assertEqual(front.returncode, 1)
        self.assertEqual(self.version(), "new")
        self.assertEqual((self.staged / "Contents" / "version").read_text(), "old")

    def test_undeletable_previous_app_is_only_a_warning(self) -> None:
        self.set_immutable(self.target / "Contents" / "version")

        front = self.start()

        self.assertIn("警告", self.finish(front))
        self.assertEqual(front.returncode, 0)
        self.assertEqual(self.version(), "new")
        self.assertEqual(self.opened_versions(), ["new"])

    def test_second_run_is_refused_while_first_is_waiting(self) -> None:
        orbe = self.run_orbe()
        first = self.start()
        orbe.receive()

        second = self.start()

        self.assertIn("すでに実行中", self.finish(second))
        self.assertEqual(second.returncode, 1)
        orbe.respond(result={"accepted": True})
        orbe.quit()
        output = self.finish(first)
        self.assertEqual(first.returncode, 0, output)
        self.assert_replaced()

    def test_next_run_can_start_as_soon_as_success_is_reported(self) -> None:
        # ログを開いたままのプロセスを残し、入れ替えの側が終わるだけではロックが外れないようにする。
        keeps_log_open = ["/bin/sh", "-c", 'sleep 5 & exec "$0" "$1"', str(self.state_dir / "open")]
        first = self.start(OPEN=keeps_log_open)
        output = self.finish(first)
        self.assertEqual(first.returncode, 0, output)

        second = self.start()

        output = self.finish(second)
        self.assertEqual(second.returncode, 0, output)
        self.assertEqual(self.opened_versions(), ["new", "new"])

    def test_new_app_is_copied_before_detaching(self) -> None:
        caller = self.state_dir / "copied-by"
        tools = self.state_dir / "tools"
        tools.mkdir()
        (tools / "cp").write_text(f'#!/bin/sh\necho $PPID >"{caller}"\nexec /bin/cp "$@"\n')
        (tools / "cp").chmod(0o755)

        with mock.patch.dict(os.environ, {"PATH": f"{tools}:{os.environ['PATH']}"}):
            front = self.start()

        output = self.finish(front)
        self.assertEqual(front.returncode, 0, output)
        self.assertEqual(int(caller.read_text()), front.pid, "実行元が終わった後も、新しい .app を読んでいる")
        self.assert_replaced()

    def test_interrupt_while_copying_leaves_no_copy(self) -> None:
        tools = self.state_dir / "tools"
        tools.mkdir()
        for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            with self.subTest(number.name):
                (tools / "cp").write_text(f'#!/bin/sh\n/bin/cp "$@"\nkill -{number.value} $PPID\n')
                (tools / "cp").chmod(0o755)

                with mock.patch.dict(os.environ, {"PATH": f"{tools}:{os.environ['PATH']}"}):
                    front = self.start()

                self.finish(front)
                self.assertEqual(front.returncode, -number)
                self.assert_untouched()

    def test_swap_continues_after_caller_is_killed(self) -> None:
        orbe = self.run_orbe()
        front = self.start()
        orbe.receive()
        self.assertTrue(any("待機" in line for line in front.stdout))

        children = subprocess.run(["pgrep", "-P", str(front.pid)], capture_output=True, text=True)
        os.killpg(front.pid, signal.SIGKILL)
        front.wait(timeout=TIMEOUT_SEC)

        self.assertEqual(children.stdout, "", "実行元の子孫をたどる停止に巻き込まれる")
        orbe.respond(result={"accepted": True})
        orbe.quit()
        self.assertTrue(self.finish_detached().endswith("==> 完了\n"))
        self.assert_replaced()

    def test_swap_finishes_while_the_display_is_suspended(self) -> None:
        orbe = self.run_orbe()
        front = self.start()
        orbe.receive()
        self.assertTrue(any("待機" in line for line in front.stdout))

        front.send_signal(signal.SIGSTOP)
        self.addCleanup(self.finish, front)
        self.addCleanup(front.send_signal, signal.SIGCONT)

        orbe.respond(result={"accepted": True})
        orbe.quit()
        self.assertTrue(self.finish_detached().endswith("==> 完了\n"))
        self.assertIsNone(front.poll(), "表示の側が終わるまで、ロックが外れない")
        self.assert_replaced()

    def test_interrupt_stops_only_the_display(self) -> None:
        orbe = self.run_orbe()
        front = self.start()
        orbe.receive()
        self.assertTrue(any("待機" in line for line in front.stdout))

        os.killpg(front.pid, signal.SIGINT)

        self.assertIn("入れ替えは続いています", front.stdout.read())
        front.wait(timeout=TIMEOUT_SEC)
        orbe.respond(result={"accepted": True})
        orbe.quit()
        self.assertTrue(self.finish_detached().endswith("==> 完了\n"))
        self.assert_replaced()

    def test_sandbox_removal_excludes_swap_until_state_is_gone(self) -> None:
        (self.state_dir / ".sandbox").mkdir()
        lifecycle = importlib.import_module("sandbox-lifecycle")

        def remove(state_dir: str) -> None:
            with self.assertRaisesRegex(SystemExit, "すでに実行中"):
                SWAP.begin(str(self.new), str(self.target))

        with (
            mock.patch.object(lifecycle, "end_processes"),
            mock.patch.object(lifecycle, "remove", side_effect=remove) as removed,
        ):
            lifecycle.stop(str(self.state_dir))

        removed.assert_called_once()

    def test_swap_after_sandbox_removal_does_not_recreate_state(self) -> None:
        removed = self.state_dir / "removed"
        new = self.make_app("Sandbox.app", "new", state_dir=removed)

        done = subprocess.run(
            [sys.executable, "-B", LIFECYCLE_PATH, "swap", removed, new], capture_output=True, text=True
        )

        self.assertEqual(done.returncode, 1)
        self.assertIn("片付いている", done.stderr)
        self.assertFalse(removed.exists())


if __name__ == "__main__":
    unittest.main()
