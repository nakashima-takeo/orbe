#!/usr/bin/env python3
"""指定したチャネルの配布用エージェントプラグインを組み立てます。"""

import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile
from typing import Iterator, Optional, Sequence

RELEASE_PLUGIN_NAME = "orbe-agent"
DEV_PLUGIN_NAME = "orbe-agent-dev"
ALLOWED_DEV_TOKENS = frozenset(
    {DEV_PLUGIN_NAME, "orbe-agent-status.sh", "orbe-agent-request.sh"})
TOKEN_RE = re.compile(r"[A-Za-z0-9_.-]+")
CODEX_SHARED_FILES = ("hooks/orbe-agent-status.sh", "mcp/orbe-mcp.sh", "mcp/empty-server.pl")


def package_paths(root: Path) -> Iterator[Path]:
    def raise_error(error: OSError) -> None:
        raise error

    for directory, dirs, files in os.walk(root, followlinks=False, onerror=raise_error):
        if ".DS_Store" in dirs:
            dirs.remove(".DS_Store")
        for name in dirs + files:
            if name != ".DS_Store":
                yield Path(directory) / name


def resolve_output(output: Path) -> Path:
    if not output.name or output.name == ".." or output.is_symlink():
        raise ValueError(f"出力先には通常のディレクトリを指定してください。{output}")

    # 未作成の部分は、既存のディレクトリから順に作成できる名前だけを受け付ける。
    existing = output
    while existing.name and not existing.exists():
        if existing.name == ".." or existing.is_symlink():
            raise ValueError(f"出力先の親を解決できません。{existing}")
        existing = existing.parent
    if not existing.is_dir():
        raise ValueError(f"ディレクトリを指定してください。{existing}")
    return existing.resolve(strict=True) / output.relative_to(existing)


def traverses(path: Path, directory: Path) -> bool:
    if not directory.exists():
        return False
    path = path.absolute()
    for part in (path, *path.parents):
        # 大文字小文字を区別しないボリュームでも同じディレクトリを検出する。
        if part.exists() and directory.samefile(part):
            return True
        # リンク先がさらにリンクの場合も、置換で消える経路を検出する。
        if part.is_symlink():
            target = part.parent.resolve(strict=True) / part.readlink()
            if traverses(target, directory):
                return True
    return False


def validate_inputs(source: Path, output: Path) -> tuple[Path, Path]:
    if not source.is_dir():
        raise ValueError(f"原本のディレクトリが見つかりません。{source}")
    src = source.resolve(strict=True)
    dst = resolve_output(output)
    if traverses(dst, src) or traverses(source, dst):
        raise ValueError(f"原本と出力先が重複しています。{source} / {output}")
    if traverses(output.parent, dst):
        raise ValueError(f"出力先の指定に自身の配下を含んでいます。{output}")

    links = sorted(str(path.relative_to(src)) for path in package_paths(src) if path.is_symlink())
    if links:
        raise ValueError("原本にシンボリックリンクが含まれています。\n" + "\n".join(links))
    return src, dst


def assemble_codex(package: Path) -> None:
    # codex の hook の承認は導入先全体に結び付くため、他の CLI と共有するファイルだけを複製する。
    for relative in CODEX_SHARED_FILES:
        source = package / "plugins" / RELEASE_PLUGIN_NAME / relative
        target = package / "codex" / RELEASE_PLUGIN_NAME / relative
        if target.exists():
            raise ValueError(f"共有ファイルの重複配置を検出しました。{target.relative_to(package)}")
        if not source.is_file():
            raise ValueError(f"共有ファイルが見つかりません。{source.relative_to(package)}")
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)


@contextmanager
def edit_manifest(package: Path, relative: str) -> Iterator[dict]:
    path = package / relative
    try:
        manifest = json.loads(path.read_text(encoding="utf-8"))
        yield manifest
    except (ValueError, KeyError, IndexError, TypeError) as error:
        raise ValueError(f"{relative}: {error}") from error
    # Codex の hook の承認はマニフェストのバイト列にも依存する。
    path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False), encoding="utf-8")


def rename_key(entries: dict) -> None:
    if not isinstance(entries, dict) or RELEASE_PLUGIN_NAME not in entries:
        raise ValueError(f"改名対象のキーがありません。{RELEASE_PLUGIN_NAME}")
    if DEV_PLUGIN_NAME in entries:
        raise ValueError(f"改名先のキーが既に存在します。{DEV_PLUGIN_NAME}")
    entries[DEV_PLUGIN_NAME] = entries.pop(RELEASE_PLUGIN_NAME)


def rename_for_dev(package: Path) -> None:
    name = DEV_PLUGIN_NAME
    for root in ("plugins", "codex"):
        (package / root / RELEASE_PLUGIN_NAME).rename(package / root / name)

    with edit_manifest(package, ".claude-plugin/marketplace.json") as marketplace:
        marketplace["name"] = name
        marketplace["plugins"][0]["name"] = name
        marketplace["plugins"][0]["source"] = f"./plugins/{name}"
    with edit_manifest(package, ".agents/plugins/marketplace.json") as marketplace:
        marketplace["name"] = name
        marketplace["plugins"][0]["name"] = name
        marketplace["plugins"][0]["source"]["path"] = f"./codex/{name}"

    with edit_manifest(package, f"plugins/{name}/plugin.json") as plugin:
        plugin["name"] = name
    for relative in (
        f"plugins/{name}/.claude-plugin/plugin.json",
        f"codex/{name}/.codex-plugin/plugin.json",
    ):
        with edit_manifest(package, relative) as plugin:
            plugin["name"] = name
            rename_key(plugin["mcpServers"])
    with edit_manifest(package, f"plugins/{name}/mcp_config.json") as config:
        rename_key(config["mcpServers"])
    with edit_manifest(package, f"plugins/{name}/hooks.json") as hooks:
        rename_key(hooks)


def is_forbidden_token(token: str) -> bool:
    return RELEASE_PLUGIN_NAME in token and token not in ALLOWED_DEV_TOKENS


def validate_package(package: Path, channel: str) -> None:
    errors = []
    for path in sorted(package_paths(package), key=str):
        relative = path.relative_to(package)
        if channel == "dev" and any(is_forbidden_token(part) for part in relative.parts):
            errors.append(str(relative))
        if not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            errors.append(f"{relative}: UTF-8 として読み取れません。")
            continue
        if channel == "dev":
            for number, line in enumerate(text.splitlines(), 1):
                if any(is_forbidden_token(token) for token in TOKEN_RE.findall(line)):
                    errors.append(f"{relative}:{number}: {line}")
    if errors:
        raise ValueError("プラグイン名または文字コードに誤りがあります。\n" + "\n".join(errors))


def install_package(package: Path, output: Path) -> None:
    if not output.exists():
        os.replace(package, output)
        return

    # 復元失敗時にも退避先を残すため、一時作業ディレクトリの外に確保する。
    backup = Path(tempfile.mkdtemp(dir=output.parent, prefix=".agent-plugin-backup-"))
    try:
        os.replace(output, backup)
    except OSError:
        backup.rmdir()
        raise

    try:
        os.replace(package, output)
    except OSError as error:
        try:
            os.replace(backup, output)
        except OSError as restore_error:
            raise RuntimeError(
                f"{error}\n既存の出力を復元できませんでした。{restore_error}\n退避先は {backup} です。"
            ) from restore_error
        raise

    try:
        shutil.rmtree(backup)
    except OSError as cleanup_error:
        print(
            f"新しい出力を配置しましたが、退避先を削除できませんでした。\n{cleanup_error}\n退避先は {backup} です。",
            file=sys.stderr,
        )


def assemble(source: Path, output: Path, channel: str) -> None:
    source, output = validate_inputs(source, output)
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        package = Path(temp) / "agent-plugin"
        shutil.copytree(source, package, ignore=shutil.ignore_patterns(".DS_Store"))
        assemble_codex(package)
        if channel == "dev":
            rename_for_dev(package)
        validate_package(package, channel)
        install_package(package, output)


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--channel", required=True, choices=("dev", "release"))
    args = parser.parse_args(argv)
    try:
        assemble(args.source, args.output, args.channel)
    except (OSError, ValueError, RuntimeError) as error:
        print(f"エージェントプラグインの組み立てに失敗しました。\n{error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
