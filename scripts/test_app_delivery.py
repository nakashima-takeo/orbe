"""常用の開発版と公開版のビルド構成と、常用の開発版を入れ替える条件の契約。"""

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parent


class AppDeliveryTests(unittest.TestCase):
    """落ちたときは、起動しない版が常用の開発版を置き換えるか、最適化していない版が公開されるおそれがある。"""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.scripts = self.root / "scripts"
        self.scripts.mkdir()
        (self.scripts / "python3").symlink_to(sys.executable)
        self.replaced = self.root / "replaced"
        (self.scripts / "swap-app.py").write_text(
            f"from pathlib import Path\nimport sys\nPath({str(self.replaced)!r}).write_text(sys.argv[1])\n"
        )

    def stub(self, name, command):
        path = self.scripts / name
        path.write_text(f"#!/bin/sh\n{command}\n")
        path.chmod(0o755)

    def run_script(self, name):
        script = shutil.copy(SCRIPTS / name, self.scripts)
        return subprocess.run(
            ["bash", script],
            cwd=self.root, capture_output=True, text=True, timeout=30,
            env={"PATH": f"{self.scripts}:{os.defpath}"},
        )

    def test_installed_app_is_replaced_only_after_the_new_build_passes_the_launch_check(self):
        for failing in ("build", "start", "stop", None):
            with self.subTest(failing=failing):
                self.replaced.unlink(missing_ok=True)
                self.stub("build-app.sh", f"[ build != {failing} ]")
                self.stub(
                    "sandbox-run.sh",
                    f'[ "$1" != {failing} ] || exit 1\n'
                    'case "$1" in\n'
                    '  start) printf "%s\\n" "$@" >checked && mkdir -p state\n'
                    '    echo "state_dir=$PWD/state" && echo smoke=ok ;;\n'
                    '  stop) [ ! -d "$2" ] || rmdir "$2" ;;\n'
                    "esac",
                )

                result = self.run_script("install.sh")

                self.assertEqual(result.returncode == 0, failing is None, result.stderr)
                self.assertEqual(self.replaced.exists(), failing is None)
        checked = (self.root / "checked").read_text().splitlines()
        self.assertIn(self.replaced.read_text(), checked, "起動を確認していない .app に入れ替えている")
        self.assertIn("--unattended", checked, "起動確認のウィンドウが利用者の画面に出る")
        self.assertFalse((self.root / "state").exists(), "起動確認に使った隔離インスタンスが残っている")

    def test_installed_and_public_apps_are_optimized_builds(self):
        shutil.copy(SCRIPTS / "build-app.sh", self.scripts)
        self.stub("security", "echo Developer ID Application")
        self.stub("swift", 'echo "$*" >requested\nexit 1')
        requested = self.root / "requested"
        for script in ("install.sh", "release-app.sh"):
            with self.subTest(script=script):
                requested.unlink(missing_ok=True)

                self.run_script(script)

                self.assertIn("-c release", requested.read_text())


if __name__ == "__main__":
    unittest.main()
