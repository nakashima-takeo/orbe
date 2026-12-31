#!/usr/bin/env python3
"""配布用エージェントプラグインの組み立て契約のテスト。"""

from contextlib import redirect_stderr
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

SCRIPT_PATH = Path(__file__).resolve().with_name("assemble-agent-plugin.py")
SOURCE = SCRIPT_PATH.parents[1] / "app/agent-plugin"
SPEC = importlib.util.spec_from_file_location("assemble_agent_plugin", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
ASSEMBLER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ASSEMBLER)


def run_cli(source: Path, output: Path, channel: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, "-B", SCRIPT_PATH, source, output, "--channel", channel],
        capture_output=True,
        encoding="utf-8",
    )


def read_json(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def snapshot(root: Path) -> dict:
    entries = {}
    for path in (root, *root.rglob("*")):
        mode = path.lstat().st_mode
        content = None
        if stat.S_ISLNK(mode):
            content = path.readlink()
        elif stat.S_ISREG(mode):
            content = path.read_bytes()
        entries[path.relative_to(root)] = (mode, content)
    return entries


class AssembleAgentPluginTests(unittest.TestCase):
    """導入元と名前の不整合は、各 CLI の状態報告や MCP 接続の失敗、別チャネルへの誤登録を招く。"""

    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.output = self.root / "agent-plugin"

    def copy_source(self) -> Path:
        source = shutil.copytree(SOURCE, self.root / "app/agent-plugin", symlinks=True)
        for path in source.rglob("*"):
            self.assertFalse(path.is_symlink(), path)
        return source

    def assemble(
        self, source: Path, output: Path, channel: str = "dev", *, expected_status: int = 0
    ) -> str:
        with redirect_stderr(io.StringIO()) as stderr:
            status = ASSEMBLER.main([str(source), str(output), "--channel", channel])
        self.assertEqual(status, expected_status, stderr.getvalue())
        return stderr.getvalue()

    def assert_executable(self, path: Path) -> None:
        self.assertTrue(path.is_file(), path)
        self.assertTrue(path.stat().st_mode & stat.S_IXUSR, path)

    def assert_hook_command(
        self, cli: str, command: str, script: str = "hooks/orbe-agent-status.sh"
    ) -> None:
        root = {"claude": "${CLAUDE_PLUGIN_ROOT}", "codex": "${PLUGIN_ROOT}", "agy": "."}[cli]
        self.assertEqual(shlex.split(command)[0], f"{root}/{script}")
        if cli != "agy":
            # シェルによる変数展開と空白を含むパスの保護には二重引用符が必要。
            self.assertIn(command.split(maxsplit=1)[0], (f'"{root}"/{script}', f'"{root}/{script}"'))

    def assert_commands(self, cli: str, root: Path, events: dict, servers: dict) -> None:
        self.assertTrue(events)
        for event, groups in events.items():
            waits = cli == "claude" and event == "PermissionRequest"
            script = "request" if waits else "status"
            self.assertTrue(groups)
            for group in groups:
                commands = group.get("hooks", [group])
                self.assertTrue(commands)
                for hook in commands:
                    self.assert_hook_command(
                        cli, hook["command"], f"hooks/orbe-agent-{script}.sh")
        self.assertEqual(set(servers), {root.name})
        server = servers[root.name]
        if cli == "codex":
            self.assertEqual(server["cwd"], ".")
            self.assertEqual(server["args"], ["codex"])
        mcp_prefix = "${CLAUDE_PLUGIN_ROOT}" if cli == "claude" else "."
        self.assertEqual(server["command"], f"{mcp_prefix}/mcp/orbe-mcp.sh")
        if cli == "claude":
            self.assert_executable(root / "hooks/orbe-agent-request.sh")
        self.assert_executable(root / "hooks/orbe-agent-status.sh")
        self.assert_executable(root / "mcp/orbe-mcp.sh")

    def assert_manifests(self, package: Path, name: str) -> None:
        plugin = package / "plugins" / name
        codex = package / "codex" / name
        for root in (plugin, codex):
            self.assertEqual(list(root.parent.iterdir()), [root])
            self.assertTrue(root.is_dir())

        claude_market = read_json(package / ".claude-plugin/marketplace.json")
        codex_market = read_json(package / ".agents/plugins/marketplace.json")
        for market in (claude_market, codex_market):
            self.assertEqual(market["name"], name)
            self.assertEqual([entry["name"] for entry in market["plugins"]], [name])
        self.assertEqual(claude_market["plugins"][0]["source"], f"./plugins/{name}")
        codex_source = codex_market["plugins"][0]["source"]
        self.assertEqual(codex_source["source"], "local")
        self.assertEqual(codex_source["path"], f"./codex/{name}")

        for cli, root in (("claude", plugin), ("codex", codex)):
            manifest = read_json(root / f".{cli}-plugin/plugin.json")
            self.assertEqual(manifest["name"], name)
            self.assertEqual(manifest["hooks"], f"./hooks/{cli}-hooks.json")
            events = read_json(root / manifest["hooks"])["hooks"]
            self.assert_commands(cli, root, events, manifest["mcpServers"])

        self.assertEqual(read_json(plugin / "plugin.json")["name"], name)
        hooks = read_json(plugin / "hooks.json")
        self.assertEqual(set(hooks), {name})
        self.assert_commands("agy", plugin, hooks[name], read_json(plugin / "mcp_config.json")["mcpServers"])

    def assert_codex_files(self, package: Path, name: str) -> None:
        codex = package / "codex" / name
        shared = {"hooks/orbe-agent-status.sh", "mcp/orbe-mcp.sh", "mcp/empty-server.pl"}
        self.assertEqual(
            {str(path.relative_to(codex)) for path in codex.rglob("*") if path.is_file()},
            shared | {".codex-plugin/plugin.json", "hooks/codex-hooks.json"},
        )
        for relative in shared:
            original = (SOURCE / "plugins/orbe-agent" / relative).read_bytes()
            self.assertEqual((package / "plugins" / name / relative).read_bytes(), original)
            self.assertEqual((codex / relative).read_bytes(), original)
        hooks = "hooks/codex-hooks.json"
        self.assertEqual((codex / hooks).read_bytes(), (SOURCE / "codex/orbe-agent" / hooks).read_bytes())

    def test_dev_codex_manifest_matches_expected_json_bytes(self) -> None:
        self.assemble(SOURCE, self.output)

        manifest = read_json(SOURCE / "codex/orbe-agent/.codex-plugin/plugin.json")
        manifest["name"] = "orbe-agent-dev"
        manifest["mcpServers"] = {"orbe-agent-dev": manifest["mcpServers"]["orbe-agent"]}
        expected = json.dumps(manifest, indent=2, ensure_ascii=False).encode("utf-8")
        path = self.output / "codex/orbe-agent-dev/.codex-plugin/plugin.json"
        self.assertEqual(path.read_bytes(), expected)

    def test_hook_commands_require_double_quoted_plugin_root(self) -> None:
        for cli, root in (("claude", "${CLAUDE_PLUGIN_ROOT}"), ("codex", "${PLUGIN_ROOT}")):
            with self.subTest(cli=cli):
                script = "hooks/orbe-agent-status.sh"
                self.assert_hook_command(cli, f'"{root}/{script}" {cli} working')
                for executable in (f"'{root}'/{script}", f"'{root}/{script}'", f"{root}/{script}"):
                    with self.subTest(executable=executable), self.assertRaises(AssertionError):
                        self.assert_hook_command(cli, f"{executable} {cli} working")

    def test_real_packages_for_all_three_clis(self) -> None:
        for channel, name in (("dev", "orbe-agent-dev"), ("release", "orbe-agent")):
            with self.subTest(channel=channel):
                package = self.root / channel
                result = run_cli(SOURCE, package, channel)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assert_executable(package / "install.sh")
                self.assert_manifests(package, name)
                self.assert_codex_files(package, name)
                for path in package.rglob("*"):
                    self.assertFalse(path.is_symlink(), path)
                    text = path.read_text(encoding="utf-8") if path.is_file() else ""
                    if channel == "dev":
                        tokens = re.findall(r"[\w.-]*orbe-agent[\w.-]*", text, re.ASCII)
                        if "orbe-agent" in path.name:
                            tokens.append(path.name)
                        scripts = {"orbe-agent-status.sh", "orbe-agent-request.sh"}
                        self.assertLessEqual(set(tokens), {name} | scripts, path)
                    else:
                        self.assertNotIn("orbe-agent-dev", path.name)
                        self.assertNotIn("orbe-agent-dev", text)

    def test_dev_reports_all_invalid_paths_and_lines_in_order_without_replacing_output(self) -> None:
        source = self.copy_source()
        self.output.mkdir()
        (self.output / "existing").write_bytes(b"original")
        (source / "extra/orbe-agent").mkdir(parents=True)
        (source / "extra/orbe-agent-dev.json").touch()
        (source / "extra/prefix-orbe-agent-status.sh").touch()
        lines = [
            "orbe-agent", "orbe-agent-foo", "foo-orbe-agent-dev", "orbe-agent-dev.json",
            "orbe-agent-status.sh.bak", "x_orbe-agent-status.sh", "orbe-agent-dev2",
        ]
        (source / "notes").write_text("先頭行\n" + "\n".join(lines), encoding="utf-8")
        config = source / "plugins/orbe-agent/mcp_config.json"
        data = read_json(config)
        data["extra"] = "orbe-agent"
        data["mcpServers"]["orbe-agent-other"] = {}
        config.write_text(json.dumps(data), encoding="utf-8")
        before = snapshot(self.root)

        result = run_cli(source, self.output, "dev")
        self.assertEqual(result.returncode, 1, result.stderr)
        errors = result.stderr.splitlines()

        expected = [
            "extra/orbe-agent", "extra/orbe-agent-dev.json", "extra/prefix-orbe-agent-status.sh",
            *(f"notes:{number}: {line}" for number, line in enumerate(lines, 2)),
        ]
        start = errors.index(expected[0])
        self.assertEqual(errors[start : start + len(expected)], expected)
        self.assertRegex(errors[-2], r'plugins/orbe-agent-dev/mcp_config\.json:\d+: +"orbe-agent-other":')
        self.assertRegex(errors[-1], r'plugins/orbe-agent-dev/mcp_config\.json:\d+: +"extra": "orbe-agent"')
        self.assertEqual(snapshot(self.root), before)

    def test_dev_accepts_exact_names_preserves_unrelated_keys_and_excludes_finder_metadata(self) -> None:
        source = self.copy_source()
        (source / ".DS_Store").write_bytes(b"\xff")
        (source / "codex/orbe-agent/.DS_Store").write_bytes(b"\xff")
        (source / "orbe-agent-dev").mkdir()
        (source / "orbe-agent-dev/orbe-agent-status.sh").write_text(
            "orbe-agent-dev@orbe-agent-dev ./hooks/orbe-agent-status.sh\n", encoding="utf-8"
        )
        plugin = source / "plugins/orbe-agent"
        config = read_json(plugin / "mcp_config.json")
        config["mcpServers"]["other"] = {"command": "other"}
        (plugin / "mcp_config.json").write_text(json.dumps(config), encoding="utf-8")
        hooks = read_json(plugin / "hooks.json")
        hooks["other"] = {"Stop": []}
        (plugin / "hooks.json").write_text(json.dumps(hooks), encoding="utf-8")

        self.assemble(source, self.output)

        dev = self.output / "plugins/orbe-agent-dev"
        self.assertEqual(read_json(dev / "mcp_config.json")["mcpServers"]["other"], {"command": "other"})
        self.assertEqual(read_json(dev / "hooks.json")["other"], {"Stop": []})
        self.assertEqual(list(self.output.rglob(".DS_Store")), [])
        self.assertTrue((self.output / "orbe-agent-dev/orbe-agent-status.sh").is_file())

    def test_dev_rejects_missing_or_conflicting_keys(self) -> None:
        source = self.copy_source()
        plugin = source / "plugins/orbe-agent"
        for filename, content in (
            ("hooks.json", {"other": {}}),
            ("mcp_config.json", {"mcpServers": {"other": {}}}),
            ("hooks.json", {"orbe-agent": {}, "orbe-agent-dev": {}}),
        ):
            with self.subTest(content=content):
                path = plugin / filename
                original = path.read_bytes()
                path.write_text(json.dumps(content), encoding="utf-8")
                error = self.assemble(source, self.output, expected_status=1)
                self.assertIn(filename, error)
                self.assertFalse(self.output.exists())
                path.write_bytes(original)

    def test_both_channels_reject_non_utf8_files(self) -> None:
        source = self.copy_source()
        (source / ".binary").write_bytes(b"\xff")
        (source / "plugins/orbe-agent/data").write_bytes(b"\x80")
        for channel in ("dev", "release"):
            with self.subTest(channel=channel):
                error = self.assemble(source, self.output, channel, expected_status=1)
                self.assertIn(".binary", error)
                self.assertIn("/data", error)
                self.assertFalse(self.output.exists())

    def test_shared_files_must_exist_only_in_plugins(self) -> None:
        source = self.copy_source()
        relative = "mcp/empty-server.pl"
        original = source / "plugins/orbe-agent" / relative
        duplicate = source / "codex/orbe-agent" / relative
        duplicate.parent.mkdir()
        shutil.copy2(original, duplicate)
        self.assertIn(f"codex/orbe-agent/{relative}", self.assemble(source, self.output, expected_status=1))
        self.assertFalse(self.output.exists())
        duplicate.unlink()
        original.unlink()
        self.assertIn(f"plugins/orbe-agent/{relative}", self.assemble(source, self.output, expected_status=1))
        self.assertFalse(self.output.exists())

    def test_source_links_are_reported_before_any_writes(self) -> None:
        source = self.copy_source()
        external = self.root / "external"
        external.mkdir()
        manifest = source / "plugins/orbe-agent/plugin.json"
        original = manifest.read_bytes()
        (external / "plugin.json").write_bytes(original)
        manifest.unlink()
        manifest.symlink_to(external / "plugin.json")
        (source / "codex/orbe-agent/mcp").symlink_to(external, target_is_directory=True)
        (source / "broken").symlink_to("missing")
        output = self.root / "new/agent-plugin"

        error = self.assemble(source, output, expected_status=1)

        self.assertEqual(
            error.splitlines()[-3:], ["broken", "codex/orbe-agent/mcp", "plugins/orbe-agent/plugin.json"]
        )
        self.assertFalse(output.parent.exists())
        self.assertEqual(list(external.iterdir()), [external / "plugin.json"])
        self.assertEqual((external / "plugin.json").read_bytes(), original)

    def test_repeated_assembly_replaces_the_whole_package_and_preserves_source(self) -> None:
        source = self.copy_source()
        before = snapshot(source)
        output = self.root / "new/resources/agent-plugin"
        self.assemble(source, output)
        first = snapshot(output)
        (output / "stale").touch()
        (output / "install.sh").write_bytes(b"modified")
        self.assemble(source, output)
        self.assertEqual(snapshot(output), first)
        self.assertEqual(snapshot(source), before)
        self.assertEqual(list(output.parent.iterdir()), [output])

    def create_existing_output(self) -> None:
        self.output.mkdir()
        self.output.chmod(0o750)
        keep = self.output / "keep"
        keep.write_bytes(b"original")
        keep.chmod(0o640)

    def test_failed_backup_or_install_preserves_existing_output_and_modes(self) -> None:
        self.create_existing_output()
        before = snapshot(self.root)
        for failure, actions in (
            ("退避失敗", [OSError("退避失敗")]),
            ("配置失敗", [mock.DEFAULT, OSError("配置失敗"), mock.DEFAULT]),
        ):
            with self.subTest(failure=failure), mock.patch.object(os, "replace", wraps=os.replace) as replace:
                replace.side_effect = actions
                error = self.assemble(SOURCE, self.output, expected_status=1)
                self.assertIn(failure, error)
                self.assertEqual(snapshot(self.root), before)

    def test_failed_restore_reports_backup_and_preserves_existing_output(self) -> None:
        self.create_existing_output()
        before = snapshot(self.output)
        with mock.patch.object(os, "replace", wraps=os.replace) as replace:
            replace.side_effect = [mock.DEFAULT, OSError("配置失敗"), OSError("復元失敗")]
            error = self.assemble(SOURCE, self.output, expected_status=1)

        (backup,) = self.root.iterdir()
        self.assertNotEqual(backup, self.output)
        self.assertIn(str(backup.resolve()), error)
        self.assertIn("配置失敗", error)
        self.assertIn("復元失敗", error)
        self.assertEqual(snapshot(backup), before)

    def test_failed_backup_cleanup_warns_after_successful_install(self) -> None:
        self.create_existing_output()
        before = snapshot(self.output)
        backup_pattern = ".agent-plugin-backup-*"
        rmtree = shutil.rmtree

        def fail_backup_cleanup(path, *args, **kwargs) -> None:
            if Path(path).match(backup_pattern):
                raise OSError("削除権限がありません。")
            rmtree(path, *args, **kwargs)

        with mock.patch.object(shutil, "rmtree", fail_backup_cleanup):
            warning = self.assemble(SOURCE, self.output)

        self.assert_manifests(self.output, "orbe-agent-dev")
        self.assertFalse((self.output / "keep").exists())
        (backup,) = self.root.glob(backup_pattern)
        self.assertEqual(snapshot(backup), before)
        self.assertIn("新しい出力を配置しました", warning)
        self.assertIn("削除権限がありません。", warning)
        self.assertIn(str(backup.resolve()), warning)

    def test_output_path_through_itself_preserves_existing_output_and_modes(self) -> None:
        self.create_existing_output()
        (self.output / "folder").mkdir()
        (self.output / "parent").symlink_to(self.root, target_is_directory=True)
        before = snapshot(self.root)

        for output in (self.output / "folder/..", self.output / "parent" / self.output.name):
            with self.subTest(output=output):
                self.assemble(SOURCE, output, expected_status=1)
                self.assertEqual(snapshot(self.root), before)

    def test_missing_directory_before_parent_reference_is_rejected_before_writing(self) -> None:
        source = self.copy_source()
        alias = self.root / "alias"
        alias.symlink_to(source, target_is_directory=True)
        before = snapshot(self.root)
        for parent in (source, alias):
            with self.subTest(parent=parent):
                self.assemble(source, parent / "extra/../../out", expected_status=1)
                self.assertEqual(snapshot(self.root), before)

    def test_source_link_inside_output_is_preserved(self) -> None:
        source = self.copy_source()
        self.create_existing_output()
        link = self.output / "src-link"
        link.symlink_to(source, target_is_directory=True)
        alias = self.root / "alias"
        alias.symlink_to(link, target_is_directory=True)
        before = snapshot(self.root)
        for path in (link, alias):
            with self.subTest(path=path):
                self.assemble(path, self.output, expected_status=1)
                self.assertEqual(link.readlink(), source)
                self.assertEqual(snapshot(self.root), before)

    def test_overlap_in_either_direction_is_rejected_before_writing(self) -> None:
        source = self.copy_source()
        alias = self.root / "alias"
        alias.symlink_to(source, target_is_directory=True)
        before = snapshot(source.parent)
        outputs = [source, source / "nested/output", source.parent, alias / "output"]
        upper = source.with_name(source.name.upper())
        if upper.exists():
            outputs.extend([upper, upper / "nested/output", self.root / "APP"])
        for output in outputs:
            with self.subTest(output=output):
                self.assemble(source, output, expected_status=1)
                self.assertEqual(snapshot(source.parent), before)

    def test_invalid_source_or_output_type_is_rejected_without_removal(self) -> None:
        file = self.root / "file"
        file.write_bytes(b"original")
        for source in (file, self.root / "missing"):
            with self.subTest(source=source):
                self.assemble(source, self.output, expected_status=1)
                self.assertFalse(self.output.exists())
        for output in (file, file / "child"):
            with self.subTest(output=output):
                self.assemble(SOURCE, output, expected_status=1)
                self.assertEqual(file.read_bytes(), b"original")

    def test_output_links_including_broken_links_are_preserved(self) -> None:
        target = self.root / "target"
        target.mkdir()
        (target / "keep").touch()
        for destination in (target, self.root / "missing"):
            with self.subTest(destination=destination):
                self.output.symlink_to(destination, target_is_directory=True)
                self.assemble(SOURCE, self.output, expected_status=1)
                self.assertEqual(self.output.readlink(), destination)
                self.assertTrue((target / "keep").is_file())
                self.assertFalse((self.root / "missing").exists())
                self.output.unlink()

    def test_channel_is_required_and_strict(self) -> None:
        for options in ((), ("--channel", "Release"), ("--chan", "dev")):
            with self.subTest(options=options):
                with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as error:
                    ASSEMBLER.main([str(SOURCE), str(self.output), *options])
                self.assertEqual(error.exception.code, 2)
                self.assertFalse(self.output.exists())


if __name__ == "__main__":
    unittest.main()
