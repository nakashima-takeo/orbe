#!/usr/bin/env python3
"""ビルド済み XCTest バンドルをターゲット分離の動的チャンク列へ分割し、並列実行・ハング監視する。

  python3 scripts/ci-test-runner.py <出力ディレクトリ> [オプション...]

- テスト一覧とバンドルは `swift build --show-bin-path` と
  `swift test list --skip-build --disable-swift-testing` から毎回動的取得する
  （あわせて Swift Testing テストの有無を確認し、検出時は未対応エラーで終了する）。
- `(bundle, target)` 単位でクラスをメソッド数降順・上限本数かつ引数長上限内にチャンク化し、
  `xctest` バイナリを既定 2 並列で直接起動して空きワーカーから消化する。
- 各ワーカーのチャンクログをワーカー単位で無出力監視し、完了時に末尾改行を保証して
  `<出力ディレクトリ>/swift-test.log` と標準出力へアトミック連結する。全チャンク完了後は
  `GITHUB_OUTPUT` へ `wall_seconds=<秒>` を記録する。
- ストール（既定 300 秒無出力）または全体時間上限（既定 2400 秒）超過時は、対象ワーカーごとに
  途中ログと `::error::` 注釈を 1 対 1 で出力し、`GITHUB_OUTPUT` へ `stalled=true` を記録、
  `xctest` 本体 PID へ `sample` を採取して `SIGTERM` 猶予後に全子孫を回収し終了コード 1 で終える。

終了コード:
  0: 全チャンクが通過した。
  1: テスト失敗・クラッシュ・ストール・時間上限超過・検出失敗。
  2: CLI 引数の不正。
  143: 親プロセスが SIGTERM / SIGINT を受信した。
"""

import argparse
from collections import defaultdict, deque
from dataclasses import dataclass
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import threading
import time
from typing import Callable, Dict, Iterable, List, Optional, Sequence, Set, TextIO, Tuple

DEFAULT_WORKERS = 2
DEFAULT_MAX_CHUNK_TESTS = 450
DEFAULT_MAX_ARG_BYTES = 65536
DEFAULT_STALL_SECONDS = 300.0
DEFAULT_LIMIT_SECONDS = 2400.0
DEFAULT_POLL_SECONDS = 5.0
DEFAULT_TERM_GRACE_SECONDS = 30.0
SIGNAL_TERM_GRACE_CAP_SECONDS = 5.0
WATCHDOG_SETTLE_SECONDS = 2.0

TEST_LINE_RE = re.compile(r"^([^.\s/]+)\.([^.\s/]+)/([^\s/]+)$")
SWIFT_TESTING_LINE_RE = re.compile(
    r"^[A-Za-z_][A-Za-z0-9_]*(?:\.[^\s/:]+)*/(?:[^\s/]+|`[^`/]+`\([^/]*\))$"
)
LAST_STARTED_RE = re.compile(r"Test Case '([^']*)' started")


class RunnerError(RuntimeError):
    """テスト検出・バンドル解決・起動の実行時エラー。"""


@dataclass(frozen=True)
class TestEntry:
    target: str
    cls: str
    method: str

    @property
    def full_name(self) -> str:
        return f"{self.target}.{self.cls}/{self.method}"


@dataclass(frozen=True)
class ClassSelection:
    target: str
    cls: str
    specifiers: Tuple[str, ...]
    test_count: int


@dataclass(frozen=True)
class TestChunk:
    index: int
    bundle: Path
    target: str
    specifiers: Tuple[str, ...]
    test_count: int
    max_class_tests: int


@dataclass
class _MutableChunk:
    bundle: Path
    target: str
    specifiers: List[str]
    arg_bytes: int
    test_count: int
    max_class_tests: int


@dataclass
class ActiveWorker:
    worker_id: int
    chunk: TestChunk
    proc: subprocess.Popen
    log_path: Path
    started_at: float
    grown_at: float
    last_size: int = 0


def build_swift_args(args: argparse.Namespace) -> List[str]:
    extra: List[str] = []
    if args.build_system:
        extra += ["--build-system", args.build_system]
    if args.configuration:
        extra += ["-c", args.configuration]
    if args.scratch_path:
        extra += ["--scratch-path", args.scratch_path]
    if args.package_path:
        extra += ["--package-path", args.package_path]
    return extra


def resolve_bin_path(build_args: Sequence[str]) -> Path:
    cmd = ["swift", "build", "--show-bin-path", *build_args]
    proc = subprocess.run(
        cmd,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout).strip()
        raise RunnerError(f"ビルド出力先の取得に失敗しました: {detail}")
    lines = [line.strip() for line in proc.stdout.splitlines() if line.strip()]
    if not lines:
        raise RunnerError("`swift build --show-bin-path` の標準出力が空です。")
    bin_path = Path(lines[-1])
    if not bin_path.is_dir():
        raise RunnerError(f"ビルド出力先ディレクトリが存在しません: {bin_path}")
    return bin_path


def parse_test_list(stdout: str) -> List[TestEntry]:
    entries: List[TestEntry] = []
    seen: Set[Tuple[str, str, str]] = set()
    for raw in stdout.splitlines():
        line = raw.strip()
        m = TEST_LINE_RE.match(line)
        if not m:
            continue
        key = (m.group(1), m.group(2), m.group(3))
        if key in seen:
            continue
        seen.add(key)
        entries.append(TestEntry(target=key[0], cls=key[1], method=key[2]))
    if not entries:
        raise RunnerError("テスト一覧から実行対象を 1 件も取得できませんでした。")
    return entries


def parse_swift_testing_list(stdout: str) -> List[str]:
    tests: List[str] = []
    seen: Set[str] = set()
    for raw in stdout.splitlines():
        line = raw.strip()
        if not line or not SWIFT_TESTING_LINE_RE.match(line):
            continue
        if line in seen:
            continue
        seen.add(line)
        tests.append(line)
    return tests


def check_no_swift_testing_tests(build_args: Sequence[str]) -> None:
    cmd = [
        "swift",
        "test",
        "list",
        "--skip-build",
        "--disable-xctest",
        "--enable-swift-testing",
        *build_args,
    ]
    proc = subprocess.run(
        cmd,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if proc.returncode != 0:
        return
    found = parse_swift_testing_list(proc.stdout)
    if found:
        sample = ", ".join(found[:3])
        raise RunnerError(
            f"Swift Testing のテストが {len(found)} 件検出されました（例: {sample}）。"
            "ci-test-runner.py は XCTest 専用のため実行できません。"
        )


def list_tests(build_args: Sequence[str]) -> List[TestEntry]:
    cmd = ["swift", "test", "list", "--skip-build", "--disable-swift-testing", *build_args]
    proc = subprocess.run(
        cmd,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout).strip()
        raise RunnerError(f"テスト一覧の取得に失敗しました: {detail}")
    check_no_swift_testing_tests(build_args)
    return parse_test_list(proc.stdout)


def select_classes(
    entries: Sequence[TestEntry],
    filters: Sequence[str] = (),
    skips: Sequence[str] = (),
) -> List[ClassSelection]:
    try:
        filter_rxs = [re.compile(p) for p in filters]
        skip_rxs = [re.compile(p) for p in skips]
    except re.error as exc:
        raise RunnerError(f"正規表現の指定が不正です: {exc}") from exc

    total_by_class: Dict[Tuple[str, str], int] = defaultdict(int)
    selected_by_class: Dict[Tuple[str, str], List[str]] = defaultdict(list)

    for entry in entries:
        key = (entry.target, entry.cls)
        total_by_class[key] += 1
        full = entry.full_name
        if filter_rxs and not any(rx.search(full) for rx in filter_rxs):
            continue
        if skip_rxs and any(rx.search(full) for rx in skip_rxs):
            continue
        selected_by_class[key].append(entry.method)

    if not selected_by_class:
        raise RunnerError("フィルタ条件に一致するテストがありません。")

    selections: List[ClassSelection] = []
    for target, cls in sorted(selected_by_class.keys()):
        methods = selected_by_class[(target, cls)]
        if len(methods) == total_by_class[(target, cls)]:
            specifiers = (f"{target}.{cls}",)
        else:
            specifiers = tuple(f"{target}.{cls}/{m}" for m in methods)
        selections.append(
            ClassSelection(
                target=target,
                cls=cls,
                specifiers=specifiers,
                test_count=len(methods),
            )
        )
    return selections


def resolve_bundles(bin_path: Path, targets: Iterable[str]) -> Dict[str, Path]:
    bundles = sorted(
        (p for p in bin_path.iterdir() if p.name.endswith(".xctest")),
        key=lambda p: p.name,
    )
    by_name = {p.name: p for p in bundles}
    package_bundles = [p for p in bundles if p.name.endswith("PackageTests.xctest")]

    resolved: Dict[str, Path] = {}
    for target in sorted(set(targets)):
        direct = by_name.get(f"{target}.xctest")
        if direct is not None:
            resolved[target] = direct
            continue
        if len(package_bundles) == 1:
            resolved[target] = package_bundles[0]
            continue
        if not package_bundles:
            raise RunnerError(
                f"ターゲット '{target}' に対応する .xctest バンドルが {bin_path} に見つかりません。"
            )
        names = ", ".join(p.name for p in package_bundles)
        raise RunnerError(
            f"ターゲット '{target}' のバンドルを一意に特定できません（候補: {names}）。"
        )
    return resolved


def resolve_xctest_binary() -> str:
    proc = subprocess.run(
        ["xcrun", "--find", "xctest"],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if proc.returncode != 0 or not proc.stdout.strip():
        detail = (proc.stderr or proc.stdout).strip()
        raise RunnerError(f"`xcrun --find xctest` の解決に失敗しました: {detail}")
    return proc.stdout.strip()


def _spec_bytes(specifiers: Sequence[str]) -> int:
    if not specifiers:
        return 0
    return sum(len(s.encode("utf-8")) for s in specifiers) + (len(specifiers) - 1)


def _split_specifiers_by_bytes(specifiers: Sequence[str], max_arg_bytes: int) -> List[List[str]]:
    pieces: List[List[str]] = []
    current: List[str] = []
    current_bytes = 0
    for spec in specifiers:
        b = len(spec.encode("utf-8"))
        added = b if not current else (1 + b)
        if current and current_bytes + added > max_arg_bytes:
            pieces.append(current)
            current = [spec]
            current_bytes = b
        else:
            current.append(spec)
            current_bytes += added
    if current:
        pieces.append(current)
    return pieces


def build_chunks(
    selections: Sequence[ClassSelection],
    bundles_by_target: Dict[str, Path],
    max_chunk_tests: int = DEFAULT_MAX_CHUNK_TESTS,
    max_arg_bytes: int = DEFAULT_MAX_ARG_BYTES,
) -> List[TestChunk]:
    """`(bundle, target)` 単位でターゲット分離を保ったままメソッド数降順チャンク列を作る。"""
    grouped: Dict[Tuple[Path, str], List[ClassSelection]] = defaultdict(list)
    for sel in selections:
        grouped[(bundles_by_target[sel.target], sel.target)].append(sel)

    raw_chunks: List[_MutableChunk] = []
    for (bundle, target) in sorted(grouped.keys(), key=lambda item: (str(item[0]), item[1])):
        ordered = sorted(grouped[(bundle, target)], key=lambda s: (-s.test_count, s.cls))
        open_buckets: List[_MutableChunk] = []
        solo_buckets: List[_MutableChunk] = []

        for sel in ordered:
            sel_bytes = _spec_bytes(sel.specifiers)
            if sel_bytes > max_arg_bytes:
                for piece in _split_specifiers_by_bytes(sel.specifiers, max_arg_bytes):
                    solo_buckets.append(
                        _MutableChunk(
                            bundle=bundle,
                            target=target,
                            specifiers=piece,
                            arg_bytes=_spec_bytes(piece),
                            test_count=len(piece),
                            max_class_tests=len(piece),
                        )
                    )
                continue

            if sel.test_count >= max_chunk_tests:
                solo_buckets.append(
                    _MutableChunk(
                        bundle=bundle,
                        target=target,
                        specifiers=list(sel.specifiers),
                        arg_bytes=sel_bytes,
                        test_count=sel.test_count,
                        max_class_tests=sel.test_count,
                    )
                )
                continue

            placed = False
            for bucket in open_buckets:
                next_bytes = bucket.arg_bytes + 1 + sel_bytes
                if bucket.test_count + sel.test_count <= max_chunk_tests and next_bytes <= max_arg_bytes:
                    bucket.specifiers.extend(sel.specifiers)
                    bucket.arg_bytes = next_bytes
                    bucket.test_count += sel.test_count
                    if sel.test_count > bucket.max_class_tests:
                        bucket.max_class_tests = sel.test_count
                    placed = True
                    break
            if not placed:
                open_buckets.append(
                    _MutableChunk(
                        bundle=bundle,
                        target=target,
                        specifiers=list(sel.specifiers),
                        arg_bytes=sel_bytes,
                        test_count=sel.test_count,
                        max_class_tests=sel.test_count,
                    )
                )

        raw_chunks.extend(solo_buckets)
        raw_chunks.extend(open_buckets)

    raw_chunks.sort(key=lambda c: (-c.max_class_tests, -c.test_count, c.specifiers[0]))
    return [
        TestChunk(
            index=i,
            bundle=c.bundle,
            target=c.target,
            specifiers=tuple(c.specifiers),
            test_count=c.test_count,
            max_class_tests=c.max_class_tests,
        )
        for i, c in enumerate(raw_chunks, 1)
    ]


def read_chunk_log_normalized(path: Path) -> str:
    try:
        if not path.exists():
            return ""
        text = path.read_bytes().decode("utf-8", errors="replace")
    except OSError:
        return ""
    if text and not text.endswith("\n"):
        text += "\n"
    return text


def extract_last_started_case(text: str) -> str:
    matches = LAST_STARTED_RE.findall(text)
    return matches[-1] if matches else "無し"


def list_descendants(pid: int) -> List[int]:
    result: List[int] = []
    seen: Set[int] = set()
    queue: deque = deque([pid])
    while queue:
        parent = queue.popleft()
        try:
            proc = subprocess.run(
                ["pgrep", "-P", str(parent)],
                capture_output=True,
                text=True,
                check=False,
            )
        except OSError:
            return result
        if proc.returncode != 0:
            continue
        for token in proc.stdout.split():
            try:
                child = int(token)
            except ValueError:
                continue
            if child not in seen and child != pid:
                seen.add(child)
                result.append(child)
                queue.append(child)
    return result


def _pid_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def _process_command(pid: int) -> str:
    try:
        proc = subprocess.run(
            ["ps", "-o", "command=", "-p", str(pid)],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            check=False,
        )
        return proc.stdout.strip()
    except OSError:
        return ""


def take_sample(pid: int, out_dir: Path, stdout: TextIO) -> None:
    sample_path = out_dir / f"sample-{pid}.txt"
    cmd_line = _process_command(pid)
    header = f"::group::sample {pid} {cmd_line}".rstrip()
    try:
        stdout.write(header + "\n")
        stdout.flush()
    except OSError:
        return
    stderr_parts: List[str] = []
    try:
        try:
            proc = subprocess.run(
                ["sample", str(pid), "5", "-file", str(sample_path)],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.PIPE,
                text=True,
                encoding="utf-8",
                errors="replace",
                check=False,
            )
            if proc.stderr:
                stderr_parts.append(proc.stderr)
            if proc.returncode != 0:
                fallback = subprocess.run(
                    ["sudo", "-n", "sample", str(pid), "5", "-file", str(sample_path)],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.PIPE,
                    text=True,
                    encoding="utf-8",
                    errors="replace",
                    check=False,
                )
                if fallback.stderr:
                    stderr_parts.append(fallback.stderr)
        except OSError as exc:
            stderr_parts.append(f"sample 実行に失敗しました: {exc}\n")

        content = read_chunk_log_normalized(sample_path)
        if content:
            try:
                stdout.write(content)
                stdout.flush()
            except OSError:
                pass
        elif stderr_parts:
            err_text = "".join(stderr_parts)
            if err_text and not err_text.endswith("\n"):
                err_text += "\n"
            try:
                stdout.write(err_text)
                stdout.flush()
            except OSError:
                pass
    finally:
        try:
            stdout.write("::endgroup::\n")
            stdout.flush()
        except OSError:
            pass


def _safe_kill(pid: int, sig: int) -> None:
    try:
        os.kill(pid, sig)
    except OSError:
        pass


def _safe_killpg(pgid: int, sig: int) -> None:
    try:
        os.killpg(pgid, sig)
    except OSError:
        pass


def _worker_has_exited(proc: subprocess.Popen) -> bool:
    if proc.returncode is not None:
        return True
    if hasattr(os, "waitid") and hasattr(os, "WNOWAIT"):
        try:
            return (
                os.waitid(
                    os.P_PID,
                    proc.pid,
                    os.WEXITED | os.WNOHANG | os.WNOWAIT,
                )
                is not None
            )
        except ChildProcessError:
            return True
        except OSError:
            return proc.poll() is not None
    return proc.poll() is not None


def terminate_workers(
    workers: Sequence[ActiveWorker],
    precollected_descendants: Dict[int, List[int]],
    precollected_pgids: Dict[int, int],
    term_grace_seconds: float = DEFAULT_TERM_GRACE_SECONDS,
    watchdog_settle_seconds: float = WATCHDOG_SETTLE_SECONDS,
    monotonic: Callable[[], float] = time.monotonic,
    sleep: Callable[[float], None] = time.sleep,
) -> None:
    if not workers:
        return

    # sample 採取中などに兄弟ワーカーが起動した別 PGID 子孫・watchdog を取りこぼさないよう再収集してマージする。
    merged_descendants: Dict[int, List[int]] = {}
    for w in workers:
        pid = w.proc.pid
        merged = list(precollected_descendants.get(pid, ()))
        seen = set(merged)
        if not _worker_has_exited(w.proc):
            for child in list_descendants(pid):
                if child not in seen:
                    seen.add(child)
                    merged.append(child)
        merged_descendants[pid] = merged

    for w in workers:
        if not _worker_has_exited(w.proc):
            _safe_kill(w.proc.pid, signal.SIGTERM)

    deadline = monotonic() + max(0.0, term_grace_seconds)
    while any(not _worker_has_exited(w.proc) for w in workers):
        remaining = deadline - monotonic()
        if remaining <= 0:
            break
        sleep(min(0.1, remaining))

    # xctest 終了直後に TestScratch の /bin/sh watchdog が一時領域を削除し終える猶予を短く取る。
    dead_children: Set[int] = set()
    if all(_worker_has_exited(w.proc) for w in workers):
        recorded_children: List[int] = []
        seen_children: Set[int] = set()
        for w in workers:
            for child in merged_descendants.get(w.proc.pid, ()):
                if child not in seen_children:
                    seen_children.add(child)
                    recorded_children.append(child)
        settle_deadline = min(deadline, monotonic() + max(0.0, watchdog_settle_seconds))
        while True:
            alive_children: List[int] = []
            for c in recorded_children:
                if c in dead_children:
                    continue
                if _pid_alive(c):
                    alive_children.append(c)
                else:
                    dead_children.add(c)
            if not alive_children:
                break
            remaining = settle_deadline - monotonic()
            if remaining <= 0:
                break
            sleep(min(0.05, remaining))

    for w in workers:
        pid = w.proc.pid
        exited = _worker_has_exited(w.proc)
        pgid = precollected_pgids.get(pid, pid)
        if w.proc.returncode is None:
            _safe_killpg(pgid, signal.SIGKILL)
        for child in merged_descendants.get(pid, ()):
            if child not in dead_children:
                _safe_kill(child, signal.SIGKILL)
        if not exited:
            for child in list_descendants(pid):
                if child not in dead_children:
                    _safe_kill(child, signal.SIGKILL)
            _safe_kill(pid, signal.SIGKILL)

    for w in workers:
        if w.proc.returncode is not None:
            continue
        try:
            w.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            _safe_kill(w.proc.pid, signal.SIGKILL)
            w.proc.wait()


def _snapshot_worker_trees(
    workers: Sequence[ActiveWorker],
) -> Tuple[Dict[int, List[int]], Dict[int, int]]:
    descendants: Dict[int, List[int]] = {}
    pgids: Dict[int, int] = {}
    for w in workers:
        pid = w.proc.pid
        if _worker_has_exited(w.proc):
            descendants[pid] = []
        else:
            descendants[pid] = list_descendants(pid)
        if w.proc.returncode is not None:
            pgids[pid] = pid
        else:
            try:
                pgids[pid] = os.getpgid(pid)
            except OSError:
                pgids[pid] = pid
    return descendants, pgids


def _write_github_output(github_output: Optional[str], line: str) -> None:
    if not github_output:
        return
    try:
        with open(github_output, "a", encoding="utf-8") as fh:
            fh.write(f"{line}\n")
    except OSError:
        pass


def run_chunks(
    chunks: Sequence[TestChunk],
    out_dir: Path,
    xctest_bin: str,
    *,
    workers: int = DEFAULT_WORKERS,
    stall_seconds: float = DEFAULT_STALL_SECONDS,
    limit_seconds: float = DEFAULT_LIMIT_SECONDS,
    poll_seconds: float = DEFAULT_POLL_SECONDS,
    term_grace_seconds: float = DEFAULT_TERM_GRACE_SECONDS,
    watchdog_settle_seconds: float = WATCHDOG_SETTLE_SECONDS,
    env: Optional[Dict[str, str]] = None,
    stdout: Optional[TextIO] = None,
    monotonic: Callable[[], float] = time.monotonic,
    sleep: Callable[[float], None] = time.sleep,
    sample_fn: Callable[[int, Path, TextIO], None] = take_sample,
    github_output: Optional[str] = None,
    install_signals: bool = True,
) -> int:
    out_stream = sys.stdout if stdout is None else stdout
    base_env = os.environ.copy() if env is None else dict(env)
    base_env["NSUnbufferedIO"] = "YES"
    gh_out = os.environ.get("GITHUB_OUTPUT") if github_output is None else github_output

    out_dir.mkdir(parents=True, exist_ok=True)
    chunks_dir = out_dir / "chunks"
    chunks_dir.mkdir(parents=True, exist_ok=True)
    combined_log_path = out_dir / "swift-test.log"

    total_chunks = len(chunks)
    worker_count = max(1, min(workers, total_chunks)) if total_chunks > 0 else max(1, workers)
    step_sleep = min(0.05, poll_seconds)

    pending: deque = deque(chunks)
    active: Dict[int, ActiveWorker] = {}
    free_worker_ids: List[int] = list(range(1, worker_count + 1))
    failed_chunks = 0
    started_at = monotonic()
    next_poll_at = started_at + poll_seconds

    previous_handlers: Dict[int, object] = {}
    received_signal: Optional[int] = None
    saved_descendants: Dict[int, List[int]] = {}
    saved_pgids: Dict[int, int] = {}

    def _handle_signal(signum: int, _frame: object) -> None:
        nonlocal received_signal
        if received_signal is None:
            received_signal = signum

    can_install_signals = install_signals and threading.current_thread() is threading.main_thread()

    try:
        if can_install_signals:
            for sig in (signal.SIGTERM, signal.SIGINT):
                previous_handlers[sig] = signal.getsignal(sig)
                signal.signal(sig, _handle_signal)

        with open(combined_log_path, "w", encoding="utf-8") as combined_log:

            def emit_both(text: str, *, ignore_os_error: bool = False) -> None:
                if not text:
                    return
                try:
                    combined_log.write(text)
                    combined_log.flush()
                except OSError:
                    if not ignore_os_error:
                        raise
                try:
                    out_stream.write(text)
                    out_stream.flush()
                except OSError:
                    if not ignore_os_error:
                        raise

            def reap_finished() -> bool:
                nonlocal failed_chunks
                reaped_any = False
                for wid in sorted(list(active.keys())):
                    w = active[wid]
                    rc = w.proc.poll()
                    if rc is None:
                        continue
                    reaped_any = True
                    del active[wid]
                    free_worker_ids.append(wid)
                    free_worker_ids.sort()

                    text = read_chunk_log_normalized(w.log_path)
                    if rc < 0:
                        text += f"Exited with signal code {-rc}\n"
                    emit_both(text)

                    elapsed = max(0.0, monotonic() - w.started_at)
                    out_stream.write(
                        f"[ci-test] chunk {w.chunk.index:02d}/{total_chunks:02d} finished "
                        f"(worker={w.worker_id}, target={w.chunk.target}, exit={rc}, {elapsed:.1f}s)\n"
                    )
                    out_stream.flush()
                    if rc != 0:
                        failed_chunks += 1
                return reaped_any

            def find_idle_workers(now: float) -> List[ActiveWorker]:
                return [
                    active[wid]
                    for wid in sorted(active.keys())
                    if (now - active[wid].grown_at) >= stall_seconds
                ]

            while pending or active:
                if received_signal is not None:
                    break

                while pending and free_worker_ids and received_signal is None:
                    chunk = pending.popleft()
                    wid = free_worker_ids.pop(0)
                    log_path = chunks_dir / f"chunk-{chunk.index:03d}.log"
                    cmd = [xctest_bin, "-XCTest", ",".join(chunk.specifiers), str(chunk.bundle)]
                    now_launch = monotonic()
                    with open(log_path, "wb") as chunk_fp:
                        proc = subprocess.Popen(
                            cmd,
                            stdin=subprocess.DEVNULL,
                            stdout=chunk_fp,
                            stderr=subprocess.STDOUT,
                            env=base_env,
                            start_new_session=True,
                        )
                    active[wid] = ActiveWorker(
                        worker_id=wid,
                        chunk=chunk,
                        proc=proc,
                        log_path=log_path,
                        started_at=now_launch,
                        grown_at=now_launch,
                        last_size=0,
                    )

                if received_signal is not None:
                    break

                if reap_finished():
                    continue
                if not active:
                    break

                now = monotonic()
                if now >= next_poll_at:
                    next_poll_at = now + poll_seconds
                    for wid in sorted(active.keys()):
                        w = active[wid]
                        try:
                            size = w.log_path.stat().st_size
                        except OSError:
                            size = w.last_size
                        if size != w.last_size:
                            w.last_size = size
                            w.grown_at = now

                    idle_workers = find_idle_workers(now)
                    limit_exceeded = (now - started_at) >= limit_seconds

                    if idle_workers or limit_exceeded:
                        # 判定直前に完了したワーカーがあれば先に回収し、誤検知と新規チャンク誤起動を防ぐ。
                        if reap_finished():
                            idle_workers = find_idle_workers(now)
                        if not idle_workers and not limit_exceeded:
                            continue
                        if not active:
                            if not pending:
                                break
                            annotation = (
                                f"::error::テストのステップが上限の {int(limit_seconds)} 秒を超えた。"
                                "最後に始まったテスト: 無し。残りのチャンクを起動せず終わらせる。\n"
                            )
                            emit_both(annotation, ignore_os_error=True)
                            _write_github_output(gh_out, "stalled=true")
                            return 1

                        if idle_workers:
                            stall_targets = [
                                (
                                    w,
                                    f"テストの出力が {int(now - w.grown_at)} 秒伸びない"
                                    f"（開始から {int(now - started_at)} 秒）",
                                )
                                for w in idle_workers
                            ]
                        else:
                            stall_targets = [
                                (
                                    active[wid],
                                    f"テストのステップが上限の {int(limit_seconds)} 秒を超えた",
                                )
                                for wid in sorted(active.keys())
                            ]

                        all_active = [active[wid] for wid in sorted(active.keys())]
                        descendants, pgids = _snapshot_worker_trees(all_active)
                        saved_descendants = descendants
                        saved_pgids = pgids

                        for w, reason in stall_targets:
                            partial = read_chunk_log_normalized(w.log_path)
                            last_case = extract_last_started_case(partial)
                            annotation = (
                                f"::error::{reason}。最後に始まったテスト: {last_case}。"
                                "配下のプロセスに sample をかけて終わらせる。\n"
                            )
                            emit_both(partial + annotation, ignore_os_error=True)

                        _write_github_output(gh_out, "stalled=true")

                        for w, _ in stall_targets:
                            if received_signal is not None:
                                break
                            pid = w.proc.pid
                            if not _worker_has_exited(w.proc) and _pid_alive(pid):
                                sample_pids = [pid]
                            else:
                                sample_pids = list(descendants.get(pid, ()))
                            for sample_pid in sample_pids:
                                if received_signal is not None:
                                    break
                                try:
                                    sample_fn(sample_pid, out_dir, out_stream)
                                except OSError:
                                    pass

                        grace = (
                            min(term_grace_seconds, SIGNAL_TERM_GRACE_CAP_SECONDS)
                            if received_signal is not None
                            else term_grace_seconds
                        )
                        terminate_workers(
                            all_active,
                            descendants,
                            pgids,
                            term_grace_seconds=grace,
                            watchdog_settle_seconds=watchdog_settle_seconds,
                            monotonic=monotonic,
                            sleep=sleep,
                        )
                        active.clear()
                        return 1

                if received_signal is not None:
                    break

                wait_for = min(step_sleep, max(0.0, next_poll_at - monotonic()))
                if wait_for > 0:
                    sleep(wait_for)

        if received_signal is not None:
            all_active = [active[wid] for wid in sorted(active.keys())]
            descendants, pgids = _snapshot_worker_trees(all_active)
            saved_descendants = descendants
            saved_pgids = pgids
            terminate_workers(
                all_active,
                descendants,
                pgids,
                term_grace_seconds=min(term_grace_seconds, SIGNAL_TERM_GRACE_CAP_SECONDS),
                watchdog_settle_seconds=watchdog_settle_seconds,
                monotonic=monotonic,
                sleep=sleep,
            )
            active.clear()
            return 143

        total_wall = max(0.0, monotonic() - started_at)
        _write_github_output(gh_out, f"wall_seconds={total_wall:.1f}")
        total_tests = sum(c.test_count for c in chunks)
        out_stream.write(
            f"[ci-test] finished {total_chunks} chunks ({total_tests} tests, "
            f"workers={worker_count}, failed_chunks={failed_chunks}, wall={total_wall:.1f}s)\n"
        )
        out_stream.flush()
        return 1 if failed_chunks > 0 else 0

    finally:
        if active:
            cleanup_workers = [active[wid] for wid in sorted(active.keys())]
            active.clear()
            try:
                snap_desc, snap_pgids = _snapshot_worker_trees(cleanup_workers)
                merged_desc: Dict[int, List[int]] = {}
                merged_pgids: Dict[int, int] = {}
                for w in cleanup_workers:
                    pid = w.proc.pid
                    combined = list(saved_descendants.get(pid, ()))
                    seen = set(combined)
                    for child in snap_desc.get(pid, ()):
                        if child not in seen:
                            seen.add(child)
                            combined.append(child)
                    merged_desc[pid] = combined
                    merged_pgids[pid] = saved_pgids.get(pid, snap_pgids.get(pid, pid))
                grace = (
                    min(term_grace_seconds, SIGNAL_TERM_GRACE_CAP_SECONDS)
                    if received_signal is not None
                    else term_grace_seconds
                )
                terminate_workers(
                    cleanup_workers,
                    merged_desc,
                    merged_pgids,
                    term_grace_seconds=grace,
                    watchdog_settle_seconds=watchdog_settle_seconds,
                    monotonic=monotonic,
                    sleep=sleep,
                )
            except BaseException:
                for w in cleanup_workers:
                    if w.proc.returncode is None:
                        _safe_killpg(saved_pgids.get(w.proc.pid, w.proc.pid), signal.SIGKILL)
                        _safe_kill(w.proc.pid, signal.SIGKILL)
                    for child in saved_descendants.get(w.proc.pid, ()):
                        _safe_kill(child, signal.SIGKILL)
                for w in cleanup_workers:
                    if w.proc.returncode is not None:
                        continue
                    try:
                        w.proc.wait(timeout=5)
                    except BaseException:
                        pass
        if can_install_signals:
            for sig, prev in previous_handlers.items():
                signal.signal(sig, prev)


def _default_workers_from_env() -> int:
    raw = os.environ.get("ORBE_CI_TEST_WORKERS")
    if raw is None or not raw.strip():
        return DEFAULT_WORKERS
    try:
        value = int(raw)
    except ValueError as exc:
        raise ValueError(f"ORBE_CI_TEST_WORKERS は整数で指定してください: {raw!r}") from exc
    if value < 1:
        raise ValueError(f"ORBE_CI_TEST_WORKERS は 1 以上を指定してください: {raw!r}")
    return value


def parse_args(argv: Sequence[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="ビルド済み XCTest をターゲット分離の動的チャンク列で並列実行します。"
    )
    parser.add_argument("out_dir", help="ログと sample の出力ディレクトリ")
    parser.add_argument(
        "--workers",
        type=int,
        default=None,
        help=f"並列ワーカー数（既定: 環境変数 ORBE_CI_TEST_WORKERS または {DEFAULT_WORKERS}）",
    )
    parser.add_argument(
        "--max-chunk-tests",
        type=int,
        default=DEFAULT_MAX_CHUNK_TESTS,
        help=f"1 チャンクの目標上限テスト本数（既定: {DEFAULT_MAX_CHUNK_TESTS}）",
    )
    parser.add_argument(
        "--max-arg-bytes",
        type=int,
        default=DEFAULT_MAX_ARG_BYTES,
        help=f"-XCTest 指定子の最大バイト数（既定: {DEFAULT_MAX_ARG_BYTES}）",
    )
    parser.add_argument(
        "--stall-seconds",
        type=float,
        default=DEFAULT_STALL_SECONDS,
        help=f"ワーカー単位の無出力打切り秒数（既定: {int(DEFAULT_STALL_SECONDS)}）",
    )
    parser.add_argument(
        "--limit-seconds",
        type=float,
        default=DEFAULT_LIMIT_SECONDS,
        help=f"全体時間上限秒数（既定: {int(DEFAULT_LIMIT_SECONDS)}）",
    )
    parser.add_argument(
        "--poll-seconds",
        type=float,
        default=DEFAULT_POLL_SECONDS,
        help=f"ログ成長確認の監視間隔秒数（既定: {int(DEFAULT_POLL_SECONDS)}）",
    )
    parser.add_argument(
        "--filter",
        action="append",
        default=[],
        dest="filters",
        help="実行するテストの正規表現（複数指定可: いずれかに一致）",
    )
    parser.add_argument(
        "--skip",
        action="append",
        default=[],
        dest="skips",
        help="除外するテストの正規表現（複数指定可: いずれかに一致したら除外）",
    )
    parser.add_argument("--build-system", default=None, help="swift build / test list へ中継する --build-system")
    parser.add_argument(
        "-c",
        "--configuration",
        default=None,
        help="swift build / test list へ中継する --configuration",
    )
    parser.add_argument("--scratch-path", default=None, help="swift build / test list へ中継する --scratch-path")
    parser.add_argument("--package-path", default=None, help="swift build / test list へ中継する --package-path")

    args = parser.parse_args(argv)
    if args.workers is None:
        try:
            args.workers = _default_workers_from_env()
        except ValueError as exc:
            parser.error(str(exc))
    if args.workers < 1:
        parser.error("--workers は 1 以上を指定してください")
    if args.max_chunk_tests < 1:
        parser.error("--max-chunk-tests は 1 以上を指定してください")
    if args.max_arg_bytes < 256:
        parser.error("--max-arg-bytes は 256 以上を指定してください")
    if args.stall_seconds <= 0:
        parser.error("--stall-seconds は 0 より大きい値を指定してください")
    if args.limit_seconds <= 0:
        parser.error("--limit-seconds は 0 より大きい値を指定してください")
    if args.poll_seconds <= 0:
        parser.error("--poll-seconds は 0 より大きい値を指定してください")
    return args


def main(argv: Optional[Sequence[str]] = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    try:
        build_args = build_swift_args(args)
        bin_path = resolve_bin_path(build_args)
        entries = list_tests(build_args)
        selections = select_classes(entries, filters=args.filters, skips=args.skips)
        bundles_by_target = resolve_bundles(bin_path, (sel.target for sel in selections))
        chunks = build_chunks(
            selections,
            bundles_by_target,
            max_chunk_tests=args.max_chunk_tests,
            max_arg_bytes=args.max_arg_bytes,
        )
        xctest_bin = resolve_xctest_binary()
    except RunnerError as exc:
        print(f"エラー: {exc}", file=sys.stderr)
        return 1

    return run_chunks(
        chunks,
        Path(args.out_dir),
        xctest_bin,
        workers=args.workers,
        stall_seconds=args.stall_seconds,
        limit_seconds=args.limit_seconds,
        poll_seconds=args.poll_seconds,
    )


if __name__ == "__main__":
    sys.exit(main())
