#!/usr/bin/env python3
"""scripts/ci-test-runner.py のチャンク分割・並列実行・ストール監視・既存パーサ結合の契約テスト。"""

import importlib.util
import io
import os
from pathlib import Path
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock


def _load_script_module(module_name: str, filename: str):
    path = Path(__file__).resolve().parent / filename
    spec = importlib.util.spec_from_file_location(module_name, path)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


RUNNER = _load_script_module("ci_test_runner", "ci-test-runner.py")
TIMING = _load_script_module("test_timing", "test-timing.py")
FLAKY = _load_script_module("ci_flaky_report", "ci-flaky-report.py")


def _write_fake_xctest(directory: Path, body: str) -> Path:
    script = directory / "fake-xctest"
    script.write_text(f"#!{sys.executable}\n{body}\n", encoding="utf-8")
    script.chmod(script.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return script


def _wait_for_condition(predicate, timeout: float = 10.0) -> None:
    deadline = time.monotonic() + timeout
    while not predicate():
        if time.monotonic() >= deadline:
            raise AssertionError("同期条件がタイムアウトしました")
        time.sleep(0.01)


def _atomic_write_snippet() -> str:
    """子プロセス側で空読みレースを防ぐ原子的ファイル書き出し関数定義。"""
    return (
        "def _write_atomic(path, text):\n"
        "    tmp = path.with_name(f'{path.name}.{os.getpid()}.tmp')\n"
        "    tmp.write_text(text, encoding='utf-8')\n"
        "    os.replace(tmp, path)\n"
    )


def _read_pid_if_exists(path: Path):
    if not path.exists():
        return None
    try:
        return int(path.read_text(encoding="utf-8").strip())
    except (OSError, ValueError):
        return None


def _is_exited_or_zombie(pid: int) -> bool:
    proc = subprocess.run(
        ["ps", "-o", "stat=", "-p", str(pid)],
        capture_output=True,
        text=True,
        check=False,
    )
    stat_text = proc.stdout.strip()
    return proc.returncode != 0 or not stat_text or "Z" in stat_text


def _kill_recorded_pids(*paths: Path) -> None:
    for path in paths:
        pid = _read_pid_if_exists(path)
        if pid is not None and RUNNER._pid_alive(pid):
            RUNNER._safe_kill(pid, signal.SIGKILL)


class DiscoveryAndChunkingTests(unittest.TestCase):
    def test_parse_test_list_ignores_progress_lines_and_deduplicates(self) -> None:
        raw = "\n".join(
            [
                "[0/1] Planning build",
                "Build complete! (0.12s)",
                "",
                "OrbePathsTests.PathTests/testA",
                "OrbePathsTests.PathTests/testB",
                "OrbePathsTests.PathTests/testA",
                "OrbeTests.AlphaTests/testOne",
                "warning: stray noise",
            ]
        )
        entries = RUNNER.parse_test_list(raw)
        self.assertEqual(
            [e.full_name for e in entries],
            [
                "OrbePathsTests.PathTests/testA",
                "OrbePathsTests.PathTests/testB",
                "OrbeTests.AlphaTests/testOne",
            ],
        )

    def test_parse_test_list_rejects_empty_output(self) -> None:
        with self.assertRaises(RUNNER.RunnerError):
            RUNNER.parse_test_list("[0/1] Planning build\nBuild complete!\n")

    def test_select_classes_uses_class_specifier_for_full_match_and_method_specifiers_for_partial(
        self,
    ) -> None:
        entries = [
            RUNNER.TestEntry("OrbeTests", "AlphaTests", "testOne"),
            RUNNER.TestEntry("OrbeTests", "AlphaTests", "testTwo"),
            RUNNER.TestEntry("OrbeTests", "BetaTests", "testKeep"),
            RUNNER.TestEntry("OrbeTests", "BetaTests", "testSkipMe"),
        ]
        selected = RUNNER.select_classes(
            entries,
            filters=["AlphaTests", "BetaTests"],
            skips=["SkipMe"],
        )
        by_cls = {s.cls: s for s in selected}
        self.assertEqual(by_cls["AlphaTests"].specifiers, ("OrbeTests.AlphaTests",))
        self.assertEqual(by_cls["AlphaTests"].test_count, 2)
        self.assertEqual(by_cls["BetaTests"].specifiers, ("OrbeTests.BetaTests/testKeep",))
        self.assertEqual(by_cls["BetaTests"].test_count, 1)

    def test_select_classes_raises_when_nothing_matches_or_regex_invalid(self) -> None:
        entries = [RUNNER.TestEntry("OrbeTests", "AlphaTests", "testOne")]
        with self.assertRaises(RUNNER.RunnerError):
            RUNNER.select_classes(entries, filters=["NoSuchTest"])
        with self.assertRaises(RUNNER.RunnerError):
            RUNNER.select_classes(entries, filters=["[invalid"])

    def test_build_args_relay_forwards_all_build_options_to_all_swift_commands(self) -> None:
        args = RUNNER.parse_args(
            [
                "/tmp/out",
                "--build-system",
                "swiftbuild",
                "-c",
                "release",
                "--scratch-path",
                "/tmp/scratch",
                "--package-path",
                "/tmp/pkg",
            ]
        )
        build_args = RUNNER.build_swift_args(args)
        self.assertEqual(
            build_args,
            [
                "--build-system",
                "swiftbuild",
                "-c",
                "release",
                "--scratch-path",
                "/tmp/scratch",
                "--package-path",
                "/tmp/pkg",
            ],
        )

        with tempfile.TemporaryDirectory() as tmp:
            bin_dir = Path(tmp) / "bin"
            bin_dir.mkdir()
            recorded_cmds = []

            def fake_run(cmd, **_kwargs):
                recorded_cmds.append(cmd)
                if "build" in cmd:
                    return subprocess.CompletedProcess(cmd, 0, stdout=f"noise\n{bin_dir}\n", stderr="warning: x")
                if "--disable-xctest" in cmd:
                    return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="")
                return subprocess.CompletedProcess(
                    cmd, 0, stdout="OrbeTests.FooTests/testBar\n", stderr=""
                )

            with mock.patch.object(subprocess, "run", side_effect=fake_run):
                resolved = RUNNER.resolve_bin_path(build_args)
                entries = RUNNER.list_tests(build_args)

            self.assertEqual(resolved, bin_dir)
            self.assertEqual(len(entries), 1)
            self.assertEqual(len(recorded_cmds), 3)
            self.assertEqual(
                recorded_cmds[0],
                [
                    "swift",
                    "build",
                    "--show-bin-path",
                    "--build-system",
                    "swiftbuild",
                    "-c",
                    "release",
                    "--scratch-path",
                    "/tmp/scratch",
                    "--package-path",
                    "/tmp/pkg",
                ],
            )
            self.assertEqual(
                recorded_cmds[1],
                [
                    "swift",
                    "test",
                    "list",
                    "--skip-build",
                    "--disable-swift-testing",
                    "--build-system",
                    "swiftbuild",
                    "-c",
                    "release",
                    "--scratch-path",
                    "/tmp/scratch",
                    "--package-path",
                    "/tmp/pkg",
                ],
            )
            self.assertEqual(
                recorded_cmds[2],
                [
                    "swift",
                    "test",
                    "list",
                    "--skip-build",
                    "--disable-xctest",
                    "--enable-swift-testing",
                    "--build-system",
                    "swiftbuild",
                    "-c",
                    "release",
                    "--scratch-path",
                    "/tmp/scratch",
                    "--package-path",
                    "/tmp/pkg",
                ],
            )

    def test_parse_swift_testing_list_ignores_noise_and_extracts_tests(self) -> None:
        raw = "\n".join(
            [
                "[0/1] Planning build",
                "Build complete! (0.12s)",
                "/path/to/File.swift:10: warning: something",
                "warning: stray/noise",
                "Sources/Foo.swift",
                "build/debug",
                "OrbeTests.FooTests/testBar",
                "OrbePathsTests.PathSuite/testRoundTrip()",
                "OrbePathsTests.freeFunctionTest()",
                "OrbePathsTests.Outer/Inner/paramTest(_:)",
                "OrbePathsTests.`raw name`()",
                "OrbePathsTests.`Spaced Suite`/test()",
                "OrbePathsTests.`raw/with/slash`()",
                "OrbePathsTests.dup()/FooTests.swift:12:3",
                "OrbePathsTests.PathSuite/testRoundTrip()",
            ]
        )
        self.assertEqual(
            RUNNER.parse_swift_testing_list(raw),
            [
                "OrbePathsTests.PathSuite/testRoundTrip()",
                "OrbePathsTests.freeFunctionTest()",
                "OrbePathsTests.Outer/Inner/paramTest(_:)",
                "OrbePathsTests.`raw name`()",
                "OrbePathsTests.`Spaced Suite`/test()",
                "OrbePathsTests.`raw/with/slash`()",
                "OrbePathsTests.dup()/FooTests.swift:12:3",
            ],
        )

        # 長いドット区切り非マッチ行でバックトラッキング暴走しないことを検証する。
        long_dotted = "a" + ".x" * 200 + " "
        started = time.monotonic()
        self.assertEqual(RUNNER.parse_swift_testing_list(long_dotted), [])
        self.assertLess(time.monotonic() - started, 0.5)

    def test_list_tests_rejects_swift_testing_and_fails_closed_on_probe_error(self) -> None:
        def fake_with_swift_testing(cmd, **_kwargs):
            if "--disable-xctest" in cmd:
                return subprocess.CompletedProcess(
                    cmd,
                    0,
                    stdout="OrbePathsTests.PathSuite/testNew()\n",
                    stderr="",
                )
            return subprocess.CompletedProcess(
                cmd, 0, stdout="OrbeTests.FooTests/testBar\n", stderr=""
            )

        with mock.patch.object(subprocess, "run", side_effect=fake_with_swift_testing):
            with self.assertRaises(RUNNER.RunnerError) as ctx:
                RUNNER.list_tests([])
        self.assertIn("Swift Testing", str(ctx.exception))
        self.assertIn("OrbePathsTests.PathSuite/testNew()", str(ctx.exception))

        def fake_swift_testing_probe_failure(cmd, **_kwargs):
            if "--disable-xctest" in cmd:
                return subprocess.CompletedProcess(
                    cmd, 1, stdout="", stderr="error: swiftpm-testing-helper crashed\n"
                )
            return subprocess.CompletedProcess(
                cmd, 0, stdout="OrbeTests.FooTests/testBar\n", stderr=""
            )

        with mock.patch.object(subprocess, "run", side_effect=fake_swift_testing_probe_failure):
            with self.assertRaises(RUNNER.RunnerError) as err_ctx:
                RUNNER.list_tests([])
        self.assertIn("swiftpm-testing-helper crashed", str(err_ctx.exception))

    def test_resolve_bundles_handles_llbuild_swiftbuild_and_errors(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            ll_dir = Path(tmp) / "llbuild"
            ll_dir.mkdir()
            pkg = ll_dir / "OrbePackageTests.xctest"
            pkg.mkdir()
            resolved_ll = RUNNER.resolve_bundles(ll_dir, ["OrbeTests", "OrbePathsTests"])
            self.assertEqual(resolved_ll, {"OrbeTests": pkg, "OrbePathsTests": pkg})

            sb_dir = Path(tmp) / "swiftbuild"
            sb_dir.mkdir()
            t1 = sb_dir / "OrbeTests.xctest"
            t2 = sb_dir / "OrbePathsTests.xctest"
            t1.mkdir()
            t2.mkdir()
            # PackageTests バンドルが併存してもターゲット名一致バンドルを優先する
            (sb_dir / "OrbePackageTests.xctest").mkdir()
            resolved_sb = RUNNER.resolve_bundles(sb_dir, ["OrbeTests", "OrbePathsTests"])
            self.assertEqual(resolved_sb, {"OrbeTests": t1, "OrbePathsTests": t2})

            empty_dir = Path(tmp) / "empty"
            empty_dir.mkdir()
            with self.assertRaises(RUNNER.RunnerError):
                RUNNER.resolve_bundles(empty_dir, ["OrbeTests"])

            ambig_dir = Path(tmp) / "ambig"
            ambig_dir.mkdir()
            (ambig_dir / "APackageTests.xctest").mkdir()
            (ambig_dir / "BPackageTests.xctest").mkdir()
            with self.assertRaises(RUNNER.RunnerError):
                RUNNER.resolve_bundles(ambig_dir, ["OrbeTests"])

    def test_build_chunks_isolates_targets_respects_limits_and_is_deterministic(self) -> None:
        shared_bundle = Path("/fake/OrbePackageTests.xctest")
        # OrbePathsTests は小クラス 9 個で合計 360 本（最大クラス 40 本）。
        # OrbeTests.MediumB + SmallB は合計 310 本だが最大クラス 250 本のため先に並ぶこと。
        path_selections = [
            RUNNER.ClassSelection("OrbePathsTests", f"PathTests{i}", (f"OrbePathsTests.PathTests{i}",), 40)
            for i in range(9)
        ]
        selections = [
            RUNNER.ClassSelection("OrbeTests", "HugeClass", ("OrbeTests.HugeClass",), 520),
            RUNNER.ClassSelection("OrbeTests", "MediumA", ("OrbeTests.MediumA",), 300),
            RUNNER.ClassSelection("OrbeTests", "MediumB", ("OrbeTests.MediumB",), 250),
            RUNNER.ClassSelection("OrbeTests", "SmallA", ("OrbeTests.SmallA",), 140),
            RUNNER.ClassSelection("OrbeTests", "SmallB", ("OrbeTests.SmallB",), 60),
            *path_selections,
            RUNNER.ClassSelection("OrbeSoundTests", "SoundTests", ("OrbeSoundTests.SoundTests",), 30),
        ]
        bundles = {s.target: shared_bundle for s in selections}

        chunks_a = RUNNER.build_chunks(selections, bundles, max_chunk_tests=450, max_arg_bytes=65536)
        chunks_b = RUNNER.build_chunks(
            list(reversed(selections)), bundles, max_chunk_tests=450, max_arg_bytes=65536
        )
        self.assertEqual(chunks_a, chunks_b, "入力順に依らず決定論的")

        # 取りこぼし 0・重複 0・全チャンクが単一ターゲット
        seen_specs = []
        for chunk in chunks_a:
            targets_in_chunk = {spec.split(".", 1)[0] for spec in chunk.specifiers}
            self.assertEqual(targets_in_chunk, {chunk.target}, "単一バンドルでも異ターゲットを混在させない")
            seen_specs.extend(chunk.specifiers)
        self.assertEqual(sorted(seen_specs), sorted(s.specifiers[0] for s in selections))
        self.assertEqual(sum(c.test_count for c in chunks_a), sum(s.test_count for s in selections))

        # 520 本の上限超クラスは単独かつ先頭へ配置し、以降は最大クラス本数降順で並ぶ
        self.assertEqual(chunks_a[0].specifiers, ("OrbeTests.HugeClass",))
        self.assertEqual(chunks_a[0].test_count, 520)
        for chunk in chunks_a[1:]:
            self.assertLessEqual(chunk.test_count, 450)
        max_classes = [c.max_class_tests for c in chunks_a]
        self.assertEqual(max_classes, sorted(max_classes, reverse=True))
        medium_b_pos = next(i for i, c in enumerate(chunks_a) if "OrbeTests.MediumB" in c.specifiers)
        paths_pos = next(i for i, c in enumerate(chunks_a) if c.target == "OrbePathsTests")
        self.assertLess(
            medium_b_pos,
            paths_pos,
            "合計本数が多い小クラス群（360 本）より最大クラスが大きいチャンク（250 本）を先頭側へ並べる",
        )

    def test_build_chunks_splits_by_max_arg_bytes_including_partial_class(self) -> None:
        bundle = Path("/fake/OrbeTests.xctest")
        methods = tuple(f"OrbeTests.PartialClass/testMethodNumber{i:03d}" for i in range(20))
        # open_buckets 側の複数クラスでも、合計本数が上限以内なのに引数バイト数上限を超えるケースを含める
        packed_classes = [
            RUNNER.ClassSelection(
                "OrbeTests",
                f"LongNamedClassNumber{i:02d}",
                (f"OrbeTests.LongNamedClassNumber{i:02d}",),
                2,
            )
            for i in range(10)
        ]
        selections = [
            RUNNER.ClassSelection("OrbeTests", "PartialClass", methods, len(methods)),
            *packed_classes,
        ]
        chunks = RUNNER.build_chunks(
            selections,
            {"OrbeTests": bundle},
            max_chunk_tests=450,
            max_arg_bytes=120,
        )
        packed_chunks = [c for c in chunks if any("LongNamedClassNumber" in s for s in c.specifiers)]
        self.assertGreater(len(packed_chunks), 1, "複数クラス結合でも max_arg_bytes 超過時は別チャンクへ分ける")
        all_specs = []
        for chunk in chunks:
            joined = ",".join(chunk.specifiers)
            self.assertLessEqual(len(joined.encode("utf-8")), 120)
            all_specs.extend(chunk.specifiers)
        expected = list(methods) + [s.specifiers[0] for s in packed_classes]
        self.assertEqual(sorted(all_specs), sorted(expected))


class ExecutionAndParserContractTests(unittest.TestCase):
    def setUp(self) -> None:
        super().setUp()
        env_patcher = mock.patch.dict(os.environ, {}, clear=False)
        env_patcher.start()
        self.addCleanup(env_patcher.stop)
        os.environ.pop("GITHUB_OUTPUT", None)

    def test_parallel_success_concatenates_atomically_and_passes_real_timing_and_flaky_parsers(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            out_dir = root / "logs"
            overlap_dir = root / "overlap"
            overlap_dir.mkdir()
            gh_output = root / "github_output.txt"
            # 2 ワーカーが実際に同時稼働し、末尾改行なしチャンクも含めて正常連結されることを検証する。
            fake_xctest = _write_fake_xctest(
                root,
                f"""
import os, sys, time
from pathlib import Path
assert os.environ.get("NSUnbufferedIO") == "YES"
{_atomic_write_snippet()}
spec_arg = sys.argv[2]
specs = spec_arg.split(",")
overlap_dir = Path({str(overlap_dir)!r})
overlapped = overlap_dir / "overlapped.ok"
active_marker = overlap_dir / f"{{os.getpid()}}.active"
_write_atomic(active_marker, spec_arg)
try:
    deadline = time.monotonic() + 5.0
    while not overlapped.exists() and time.monotonic() < deadline:
        if len(list(overlap_dir.glob("*.active"))) >= 2:
            _write_atomic(overlapped, "yes")
            break
        time.sleep(0.01)

    print("Test Suite 'Selected tests' started at 2026-12-28 00:00:00.000.", flush=True)
    for idx, spec in enumerate(specs):
        target_cls = spec.split("/", 1)[0]
        method = spec.split("/", 1)[1] if "/" in spec else f"testCase{{idx}}"
        print(f"Test Case '-[{{target_cls}} {{method}}]' started.", flush=True)
        print(f"Test Case '-[{{target_cls}} {{method}}]' passed (0.125 seconds).", flush=True)
    total_s = 0.125 * len(specs)
    print("Test Suite 'Selected tests' passed at 2026-12-28 00:00:01.000.", flush=True)
    # 故意に末尾改行を省いて連結時の改行補完も検証する
    sys.stdout.write(
        f"\\t Executed {{len(specs)}} tests, with 0 failures (0 unexpected) "
        f"in {{total_s:.3f}} ({{total_s + 0.010:.3f}}) seconds"
    )
    sys.stdout.flush()
finally:
    active_marker.unlink(missing_ok=True)
""",
            )
            chunks = [
                RUNNER.TestChunk(1, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.A/test1", "OrbeTests.A/test2"), 2, 2),
                RUNNER.TestChunk(2, root / "OrbePathsTests.xctest", "OrbePathsTests", ("OrbePathsTests.B/test1",), 1, 1),
                RUNNER.TestChunk(3, root / "OrbeSoundTests.xctest", "OrbeSoundTests", ("OrbeSoundTests.C/test1",), 1, 1),
            ]
            stdout_buf = io.StringIO()
            rc = RUNNER.run_chunks(
                chunks,
                out_dir,
                str(fake_xctest),
                workers=2,
                poll_seconds=1.0,
                stdout=stdout_buf,
                github_output=str(gh_output),
                install_signals=False,
            )

            self.assertEqual(rc, 0)
            gh_text = gh_output.read_text(encoding="utf-8")
            self.assertRegex(gh_text, r"^wall_seconds=\d+\.\d\n$")
            self.assertNotIn("stalled=true", gh_text)
            self.assertTrue(
                (overlap_dir / "overlapped.ok").exists(),
                "2 ワーカーが同一時点で実際に同時稼働した証拠が残る",
            )
            combined_path = out_dir / "swift-test.log"
            self.assertTrue(combined_path.exists())

            # 実 test-timing.py パーサの契約検証（問題 0 件・4 本一致）
            bundles = TIMING.parse(str(combined_path))
            self.assertEqual(len(bundles), 3)
            self.assertEqual(TIMING.problems(bundles), [])
            self.assertEqual(sum(len(b.cases) for b in bundles), 4)
            multi_summary = "\n".join(TIMING.summary(bundles))
            self.assertIn("チャンク延べ実時間", multi_summary)
            wall_val = float(gh_text.strip().split("=", 1)[1])
            with_wall_summary = "\n".join(TIMING.summary(bundles, wall_seconds=wall_val))
            self.assertIn(f"経過時間: **{wall_val:.1f} 秒**（チャンク延べ実時間", with_wall_summary)

            # 実 ci-flaky-report.py パーサの契約検証（失敗イベント 0 件）
            self.assertEqual(FLAKY.parse_test_log(combined_path.read_text(encoding="utf-8")), [])
            self.assertEqual(FLAKY.parse_test_log(stdout_buf.getvalue()), [])
            self.assertIn("[ci-test] finished 3 chunks (4 tests, workers=2, failed_chunks=0,", stdout_buf.getvalue())

    def test_partial_failure_and_mid_chunk_crash_continue_remaining_chunks_and_match_flaky_parser(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            out_dir = root / "logs"
            fake_xctest = _write_fake_xctest(
                root,
                """
import os, signal, sys

spec = sys.argv[2]
print("Test Suite 'Selected tests' started at 2026-12-28 00:00:00.000.", flush=True)
if "FailClass" in spec:
    print("Test Case '-[OrbeTests.FailClass testBad]' started.", flush=True)
    print("/repo/Tests/FailClass.swift:10: error: -[OrbeTests.FailClass testBad] : XCTAssertEqual failed: (\\"1\\") is not equal to (\\"2\\")", flush=True)
    print("Test Case '-[OrbeTests.FailClass testBad]' failed (0.050 seconds).", flush=True)
    print("Test Suite 'Selected tests' failed at 2026-12-28 00:00:00.050.", flush=True)
    print("\\t Executed 1 test, with 1 failure (0 unexpected) in 0.050 (0.055) seconds", flush=True)
    sys.exit(1)
elif "CrashClass" in spec:
    print("Test Case '-[OrbeTests.CrashClass testBoom]' started.", flush=True)
    sys.stdout.write("Fatal error: Unexpected nil")
    sys.stdout.flush()
    os.kill(os.getpid(), signal.SIGABRT)
else:
    print("Test Case '-[OrbePathsTests.OkClass testGood]' started.", flush=True)
    print("Test Case '-[OrbePathsTests.OkClass testGood]' passed (0.020 seconds).", flush=True)
    print("Test Suite 'Selected tests' passed at 2026-12-28 00:00:00.020.", flush=True)
    print("\\t Executed 1 test, with 0 failures (0 unexpected) in 0.020 (0.021) seconds", flush=True)
""",
            )
            chunks = [
                RUNNER.TestChunk(1, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.FailClass",), 1, 1),
                RUNNER.TestChunk(2, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.CrashClass",), 1, 1),
                RUNNER.TestChunk(3, root / "OrbePathsTests.xctest", "OrbePathsTests", ("OrbePathsTests.OkClass",), 1, 1),
            ]
            stdout_buf = io.StringIO()
            rc = RUNNER.run_chunks(
                chunks,
                out_dir,
                str(fake_xctest),
                workers=1,
                poll_seconds=1.0,
                stdout=stdout_buf,
                github_output="",
                install_signals=False,
            )

            self.assertEqual(rc, 1)
            log_text = (out_dir / "swift-test.log").read_text(encoding="utf-8")
            self.assertIn("OrbePathsTests.OkClass testGood", log_text, "失敗・クラッシュ後も残りチャンクを完走する")
            self.assertIn(f"Exited with signal code {int(signal.SIGABRT)}", log_text)

            for source_text in (log_text, stdout_buf.getvalue()):
                events = FLAKY.parse_test_log(source_text)
                self.assertEqual(len(events), 2)
                self.assertEqual(events[0].test, "OrbeTests.FailClass.testBad")
                self.assertEqual(events[0].kind, "fail")
                self.assertIn("XCTAssertEqual failed", events[0].summary)
                self.assertEqual(events[1].test, "OrbeTests.CrashClass.testBoom")
                self.assertEqual(events[1].kind, "crash")
                self.assertIn("Fatal error: Unexpected nil", events[1].summary)
                self.assertIn(f"Exited with signal code {int(signal.SIGABRT)}", events[1].summary)

    def test_single_worker_idle_stall_samples_stalled_pid_only_and_avoids_false_crash_on_sibling(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            out_dir = root / "logs"
            sync_dir = root / "sync"
            sync_dir.mkdir()
            gh_output = root / "github_output.txt"

            fake_xctest = _write_fake_xctest(
                root,
                f"""
import os, signal, sys, time
from pathlib import Path
{_atomic_write_snippet()}
spec = sys.argv[2]
sync_dir = Path({str(sync_dir)!r})
end_at = time.monotonic() + 60.0
print("Test Suite 'Selected tests' started at 2026-12-28 00:00:00.000.", flush=True)
if "HangClass" in spec:
    print("Test Case '-[OrbeTests.HangClass testStuck]' started.", flush=True)
    _write_atomic(sync_dir / "hang.pid", str(os.getpid()))
    while time.monotonic() < end_at:
        time.sleep(0.1)
else:
    print("Test Case '-[OrbeTests.BusyClass testProgress]' started.", flush=True)
    _write_atomic(sync_dir / "busy.pid", str(os.getpid()))
    # 仮想時計の刻みごとに親が合図を書いたら出力を伸ばし、こちらはストールしないことを保証する。
    tick = sync_dir / "grow.tick"
    seen = ""
    while time.monotonic() < end_at:
        if tick.exists():
            val = tick.read_text(encoding="utf-8")
            if val != seen:
                seen = val
                print(f"progress {{val}}", flush=True)
        time.sleep(0.01)
""",
            )
            chunks = [
                RUNNER.TestChunk(1, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.HangClass",), 1, 1),
                RUNNER.TestChunk(2, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.BusyClass",), 1, 1),
            ]

            clock = [0.0]
            step = [0]
            sampled_pids = []

            def fake_monotonic() -> float:
                return clock[0]

            def fake_sleep(dt: float) -> None:
                step[0] += 1
                if step[0] == 1:
                    # 両ワーカーが開始行をチャンクログへ書き切るのを決定論的に待つ。
                    _wait_for_condition(
                        lambda: (sync_dir / "hang.pid").exists()
                        and (sync_dir / "busy.pid").exists()
                        and "testStuck" in (out_dir / "chunks" / "chunk-001.log").read_text(encoding="utf-8")
                        and "testProgress" in (out_dir / "chunks" / "chunk-002.log").read_text(encoding="utf-8")
                    )
                    clock[0] += 5.0
                elif step[0] == 2:
                    # worker 2 だけログを伸ばして grown_at を更新させ、worker 1 だけ 300s 経過させる。
                    before = (out_dir / "chunks" / "chunk-002.log").stat().st_size
                    (sync_dir / "grow.tick").write_text("1", encoding="utf-8")
                    _wait_for_condition(
                        lambda: (out_dir / "chunks" / "chunk-002.log").stat().st_size > before
                    )
                    clock[0] += 200.0
                elif step[0] == 3:
                    clock[0] += 105.0
                else:
                    time.sleep(min(dt, 0.01))
                    clock[0] += dt

            def fake_sample(pid: int, _out_dir: Path, stdout: io.StringIO) -> None:
                sampled_pids.append(pid)
                stdout.write(f"::group::sample {pid}\nsampled\n::endgroup::\n")

            stdout_buf = io.StringIO()
            try:
                rc = RUNNER.run_chunks(
                    chunks,
                    out_dir,
                    str(fake_xctest),
                    workers=2,
                    stall_seconds=300.0,
                    limit_seconds=2400.0,
                    poll_seconds=5.0,
                    term_grace_seconds=2.0,
                    watchdog_settle_seconds=0.05,
                    stdout=stdout_buf,
                    monotonic=fake_monotonic,
                    sleep=fake_sleep,
                    sample_fn=fake_sample,
                    github_output=str(gh_output),
                    install_signals=False,
                )

                self.assertEqual(rc, 1)
                hang_pid = int((sync_dir / "hang.pid").read_text(encoding="utf-8"))
                busy_pid = int((sync_dir / "busy.pid").read_text(encoding="utf-8"))
                self.assertEqual(sampled_pids, [hang_pid], "sample はストールした xctest 本体 PID のみ対象")
                self.assertNotIn(busy_pid, sampled_pids)
                self.assertEqual(gh_output.read_text(encoding="utf-8"), "stalled=true\n")
                _wait_for_condition(lambda: not RUNNER._pid_alive(hang_pid))
                _wait_for_condition(lambda: not RUNNER._pid_alive(busy_pid))

                for source_text in ((out_dir / "swift-test.log").read_text(encoding="utf-8"), stdout_buf.getvalue()):
                    events = FLAKY.parse_test_log(source_text)
                    self.assertEqual(len(events), 1, f"健全な兄弟ワーカーを偽 crash にしない: {events}")
                    self.assertEqual(events[0].test, "OrbeTests.HangClass.testStuck")
                    self.assertEqual(events[0].kind, "stall")
                    self.assertIn("伸びない", events[0].summary)
            finally:
                _kill_recorded_pids(sync_dir / "hang.pid", sync_dir / "busy.pid")

    def test_global_limit_exceeded_emits_one_pair_per_active_worker_with_zero_false_crashes(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            out_dir = root / "logs"
            sync_dir = root / "sync"
            sync_dir.mkdir()
            gh_output = root / "github_output.txt"

            fake_xctest = _write_fake_xctest(
                root,
                f"""
import os, sys, time
from pathlib import Path
{_atomic_write_snippet()}
spec = sys.argv[2]
sync_dir = Path({str(sync_dir)!r})
end_at = time.monotonic() + 60.0
print("Test Suite 'Selected tests' started at 2026-12-28 00:00:00.000.", flush=True)
if "SlowA" in spec:
    print("Test Case '-[OrbeTests.SlowA testAlpha]' started.", flush=True)
    _write_atomic(sync_dir / "a.pid", str(os.getpid()))
else:
    print("Test Case '-[OrbePathsTests.SlowB testBeta]' started.", flush=True)
    _write_atomic(sync_dir / "b.pid", str(os.getpid()))
while time.monotonic() < end_at:
    time.sleep(0.1)
""",
            )
            chunks = [
                RUNNER.TestChunk(1, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.SlowA",), 1, 1),
                RUNNER.TestChunk(2, root / "OrbePathsTests.xctest", "OrbePathsTests", ("OrbePathsTests.SlowB",), 1, 1),
            ]

            clock = [0.0]
            step = [0]
            sampled_pids = []

            def fake_monotonic() -> float:
                return clock[0]

            def fake_sleep(dt: float) -> None:
                step[0] += 1
                if step[0] == 1:
                    _wait_for_condition(
                        lambda: (sync_dir / "a.pid").exists()
                        and (sync_dir / "b.pid").exists()
                        and "testAlpha" in (out_dir / "chunks" / "chunk-001.log").read_text(encoding="utf-8")
                        and "testBeta" in (out_dir / "chunks" / "chunk-002.log").read_text(encoding="utf-8")
                    )
                    # stall_seconds(300) より小さい伸び間隔だが limit_seconds(100) を超える状態を作る。
                    clock[0] += 120.0
                else:
                    time.sleep(min(dt, 0.01))
                    clock[0] += dt

            def fake_sample(pid: int, _out_dir: Path, stdout: io.StringIO) -> None:
                sampled_pids.append(pid)
                stdout.write(f"::group::sample {pid}\nsampled\n::endgroup::\n")

            stdout_buf = io.StringIO()
            try:
                rc = RUNNER.run_chunks(
                    chunks,
                    out_dir,
                    str(fake_xctest),
                    workers=2,
                    stall_seconds=300.0,
                    limit_seconds=100.0,
                    poll_seconds=5.0,
                    term_grace_seconds=2.0,
                    watchdog_settle_seconds=0.05,
                    stdout=stdout_buf,
                    monotonic=fake_monotonic,
                    sleep=fake_sleep,
                    sample_fn=fake_sample,
                    github_output=str(gh_output),
                    install_signals=False,
                )

                self.assertEqual(rc, 1)
                pid_a = int((sync_dir / "a.pid").read_text(encoding="utf-8"))
                pid_b = int((sync_dir / "b.pid").read_text(encoding="utf-8"))
                self.assertEqual(sampled_pids, [pid_a, pid_b])
                self.assertEqual(gh_output.read_text(encoding="utf-8"), "stalled=true\n")
                _wait_for_condition(lambda: not RUNNER._pid_alive(pid_a))
                _wait_for_condition(lambda: not RUNNER._pid_alive(pid_b))

                for source_text in ((out_dir / "swift-test.log").read_text(encoding="utf-8"), stdout_buf.getvalue()):
                    events = FLAKY.parse_test_log(source_text)
                    self.assertEqual(len(events), 2)
                    self.assertEqual([e.kind for e in events], ["stall", "stall"])
                    self.assertEqual(
                        [e.test for e in events],
                        ["OrbeTests.SlowA.testAlpha", "OrbePathsTests.SlowB.testBeta"],
                    )
            finally:
                _kill_recorded_pids(sync_dir / "a.pid", sync_dir / "b.pid")

    def test_terminate_workers_sends_sigterm_before_sigkill_and_kills_stubborn_descendants(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sync_dir = root / "sync"
            sync_dir.mkdir()

            # 子プロセス 1: SIGTERM を受けて後始末ファイルを書いてから正常終了（猶予確認）
            graceful = _write_fake_xctest(
                root,
                f"""
import os, signal, sys, time
from pathlib import Path
{_atomic_write_snippet()}
sync_dir = Path({str(sync_dir)!r})
end_at = time.monotonic() + 60.0
def on_term(_sig, _frame):
    _write_atomic(sync_dir / "graceful.cleaned", "ok")
    sys.exit(0)
signal.signal(signal.SIGTERM, on_term)
_write_atomic(sync_dir / "graceful.ready", "1")
while time.monotonic() < end_at:
    time.sleep(0.1)
""",
            )
            # 子プロセス 2: SIGTERM を無視し、孫プロセスを生む（猶予後に SIGKILL で親子とも回収されること）
            stubborn_dir = root / "stubborn"
            stubborn_dir.mkdir()
            stubborn = _write_fake_xctest(
                stubborn_dir,
                f"""
import os, signal, subprocess, sys, time
from pathlib import Path
{_atomic_write_snippet()}
sync_dir = Path({str(sync_dir)!r})
end_at = time.monotonic() + 60.0
signal.signal(signal.SIGTERM, signal.SIG_IGN)
grandchild = subprocess.Popen([sys.executable, "-c", "import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(60)"])
_write_atomic(sync_dir / "grandchild.pid", str(grandchild.pid))
_write_atomic(sync_dir / "stubborn.ready", "1")
while time.monotonic() < end_at:
    time.sleep(0.1)
""",
            )
            p1 = subprocess.Popen([str(graceful)], start_new_session=True)
            p2 = subprocess.Popen([str(stubborn)], start_new_session=True)
            grandchild_pid = None
            try:
                _wait_for_condition(
                    lambda: (sync_dir / "graceful.ready").exists()
                    and (sync_dir / "stubborn.ready").exists()
                    and (sync_dir / "grandchild.pid").exists()
                )
                grandchild_pid = int((sync_dir / "grandchild.pid").read_text(encoding="utf-8"))
                dummy_chunk = RUNNER.TestChunk(1, root / "X.xctest", "T", ("T.C",), 1, 1)
                workers = [
                    RUNNER.ActiveWorker(1, dummy_chunk, p1, root / "1.log", 0.0, 0.0),
                    RUNNER.ActiveWorker(2, dummy_chunk, p2, root / "2.log", 0.0, 0.0),
                ]
                descendants, pgids = RUNNER._snapshot_worker_trees(workers)
                self.assertIn(grandchild_pid, descendants[p2.pid])

                clock = [0.0]

                def fake_sleep(dt: float) -> None:
                    # 壁時計の競争を避け、graceful 側の後始末完了を条件待ちしてから仮想時計を猶予超過へ進める。
                    _wait_for_condition(
                        lambda: RUNNER._worker_has_exited(p1)
                        and (sync_dir / "graceful.cleaned").exists()
                    )
                    clock[0] += 35.0

                RUNNER.terminate_workers(
                    workers,
                    descendants,
                    pgids,
                    term_grace_seconds=30.0,
                    watchdog_settle_seconds=2.0,
                    monotonic=lambda: clock[0],
                    sleep=fake_sleep,
                )

                self.assertTrue((sync_dir / "graceful.cleaned").exists(), "SIGTERM 猶予で後始末できる")
                self.assertEqual(p1.poll(), 0)
                self.assertEqual(p2.poll(), -int(signal.SIGKILL))
                _wait_for_condition(lambda: not RUNNER._pid_alive(grandchild_pid))
            finally:
                for p in (p1, p2):
                    if p.poll() is None:
                        p.kill()
                        p.wait()
                if grandchild_pid is not None and RUNNER._pid_alive(grandchild_pid):
                    RUNNER._safe_kill(grandchild_pid, signal.SIGKILL)

    def test_terminate_workers_allows_watchdog_child_to_finish_after_worker_exits(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sync_dir = root / "sync"
            sync_dir.mkdir()

            # TestScratch の /bin/sh watchdog と同じく、親終了によるパイプ EOF を受けてから後始末して終了する子。
            worker_script = _write_fake_xctest(
                root,
                f"""
import os, signal, subprocess, sys, time
from pathlib import Path
{_atomic_write_snippet()}
sync_dir = Path({str(sync_dir)!r})
end_at = time.monotonic() + 60.0
def on_term(_sig, _frame):
    deadline = time.monotonic() + 10.0
    while not (sync_dir / "allow.parent_exit").exists() and time.monotonic() < deadline:
        time.sleep(0.01)
    sys.exit(0)
signal.signal(signal.SIGTERM, on_term)
watchdog_code = (
    "import os, sys, time; from pathlib import Path; "
    "sys.stdin.read(); "
    "d = Path({str(sync_dir)!r}); "
    "deadline = time.monotonic() + 10.0; "
    "\\nwhile not (d / 'allow.finish').exists() and time.monotonic() < deadline: time.sleep(0.01)\\n"
    "t = d / f'watchdog.done.{{os.getpid()}}.tmp'; t.write_text('ok', encoding='utf-8'); os.replace(t, d / 'watchdog.done')"
)
watchdog = subprocess.Popen([sys.executable, "-c", watchdog_code], stdin=subprocess.PIPE)
_write_atomic(sync_dir / "watchdog.pid", str(watchdog.pid))
_write_atomic(sync_dir / "worker.ready", "1")
while time.monotonic() < end_at:
    time.sleep(0.1)
""",
            )
            proc = subprocess.Popen([str(worker_script)], start_new_session=True)
            watchdog_pid = None
            try:
                _wait_for_condition(
                    lambda: (sync_dir / "worker.ready").exists()
                    and (sync_dir / "watchdog.pid").exists()
                )
                watchdog_pid = int((sync_dir / "watchdog.pid").read_text(encoding="utf-8"))
                dummy_chunk = RUNNER.TestChunk(1, root / "X.xctest", "T", ("T.C",), 1, 1)
                workers = [RUNNER.ActiveWorker(1, dummy_chunk, proc, root / "1.log", 0.0, 0.0)]
                descendants, pgids = RUNNER._snapshot_worker_trees(workers)
                self.assertIn(watchdog_pid, descendants[proc.pid])

                clock = [0.0]
                sleep_calls = [0]
                watchdog_settle_entered = [False]

                def fake_sleep(dt: float) -> None:
                    sleep_calls[0] += 1
                    if sleep_calls[0] == 1:
                        # 親終了待ちループに入った時点で allow.parent_exit を書き、親の終了を確定させる。
                        self.assertFalse(RUNNER._worker_has_exited(proc))
                        (sync_dir / "allow.parent_exit").write_text("1", encoding="utf-8")
                        _wait_for_condition(lambda: RUNNER._worker_has_exited(proc))
                        return
                    # 2 回目以降は確実に親終了後の watchdog 猶予ループ内。
                    watchdog_settle_entered[0] = True
                    (sync_dir / "allow.finish").write_text("1", encoding="utf-8")
                    _wait_for_condition(lambda: not RUNNER._pid_alive(watchdog_pid))
                    clock[0] += dt

                RUNNER.terminate_workers(
                    workers,
                    descendants,
                    pgids,
                    term_grace_seconds=30.0,
                    watchdog_settle_seconds=2.0,
                    monotonic=lambda: clock[0],
                    sleep=fake_sleep,
                )

                self.assertTrue(
                    watchdog_settle_entered[0],
                    "親終了後に watchdog 猶予ループへ入ったことを確認できる",
                )
                self.assertTrue(
                    (sync_dir / "watchdog.done").exists(),
                    "親の SIGTERM 終了後に watchdog 子プロセスが後始末を終える猶予がある",
                )
                self.assertEqual(proc.poll(), 0)
                _wait_for_condition(lambda: not RUNNER._pid_alive(watchdog_pid))
            finally:
                if proc.poll() is None:
                    proc.kill()
                    proc.wait()
                if watchdog_pid is not None and RUNNER._pid_alive(watchdog_pid):
                    RUNNER._safe_kill(watchdog_pid, signal.SIGKILL)

    def test_parent_sigterm_cleans_up_workers_and_exits_143(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            out_dir = root / "logs"
            sync_dir = root / "sync"
            sync_dir.mkdir()

            fake_xctest = _write_fake_xctest(
                root,
                f"""
import os, subprocess, sys, time
from pathlib import Path
{_atomic_write_snippet()}
sync_dir = Path({str(sync_dir)!r})
end_at = time.monotonic() + 60.0
child = subprocess.Popen(
    [sys.executable, "-c", "import time; time.sleep(60)"],
    start_new_session=True,
)
_write_atomic(sync_dir / "worker.pid", str(os.getpid()))
_write_atomic(sync_dir / "child.pid", str(child.pid))
while time.monotonic() < end_at:
    time.sleep(0.1)
""",
            )
            driver_code = f"""
import importlib.util, sys
from pathlib import Path
spec = importlib.util.spec_from_file_location("ci_test_runner", {str(Path(__file__).resolve().parent / 'ci-test-runner.py')!r})
mod = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = mod
spec.loader.exec_module(mod)
chunk = mod.TestChunk(1, Path({str(root / 'OrbeTests.xctest')!r}), "OrbeTests", ("OrbeTests.Wait",), 1, 1)
sys.exit(mod.run_chunks([chunk], Path({str(out_dir)!r}), {str(fake_xctest)!r}, workers=1, term_grace_seconds=0.5, watchdog_settle_seconds=0.05, github_output=""))
"""
            with subprocess.Popen(
                [sys.executable, "-c", driver_code],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            ) as parent:
                try:
                    _wait_for_condition(
                        lambda: (sync_dir / "worker.pid").exists()
                        and (sync_dir / "child.pid").exists()
                    )
                    worker_pid = int((sync_dir / "worker.pid").read_text(encoding="utf-8"))
                    child_pid = int((sync_dir / "child.pid").read_text(encoding="utf-8"))
                    self.assertNotEqual(
                        os.getpgid(child_pid),
                        os.getpgid(worker_pid),
                        "子孫は別プロセスグループで起動し、precollected_descendants 経由の回収を検証する",
                    )
                    parent.send_signal(signal.SIGTERM)
                    rc = parent.wait(timeout=15)
                    self.assertEqual(rc, 143)
                    _wait_for_condition(lambda: not RUNNER._pid_alive(worker_pid))
                    _wait_for_condition(lambda: not RUNNER._pid_alive(child_pid))
                finally:
                    if parent.poll() is None:
                        parent.kill()
                        parent.wait()
                    _kill_recorded_pids(sync_dir / "worker.pid", sync_dir / "child.pid")

    def test_signal_termination_caps_term_grace_for_ci_cancel_window(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            out_dir = root / "logs"
            sync_dir = root / "sync"
            sync_dir.mkdir()

            fake_xctest = _write_fake_xctest(
                root,
                f"""
import os, time
from pathlib import Path
{_atomic_write_snippet()}
sync_dir = Path({str(sync_dir)!r})
end_at = time.monotonic() + 60.0
_write_atomic(sync_dir / "worker.pid", str(os.getpid()))
while time.monotonic() < end_at:
    time.sleep(0.1)
""",
            )
            chunks = [
                RUNNER.TestChunk(1, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.Wait",), 1, 1)
            ]
            signaled = [False]
            captured_graces = []
            orig_terminate = RUNNER.terminate_workers

            def spy_terminate(*args, **kwargs):
                captured_graces.append(kwargs.get("term_grace_seconds"))
                return orig_terminate(*args, **kwargs)

            def fake_sleep(dt: float) -> None:
                if not signaled[0]:
                    _wait_for_condition(lambda: (sync_dir / "worker.pid").exists())
                    signaled[0] = True
                    os.kill(os.getpid(), signal.SIGTERM)
                    return
                time.sleep(min(dt, 0.01))

            try:
                with mock.patch.object(RUNNER, "terminate_workers", side_effect=spy_terminate):
                    rc = RUNNER.run_chunks(
                        chunks,
                        out_dir,
                        str(fake_xctest),
                        workers=1,
                        term_grace_seconds=30.0,
                        watchdog_settle_seconds=0.05,
                        stdout=io.StringIO(),
                        sleep=fake_sleep,
                        github_output="",
                        install_signals=True,
                    )
                self.assertEqual(rc, 143)
                self.assertEqual(captured_graces, [RUNNER.SIGNAL_TERM_GRACE_CAP_SECONDS])
                worker_pid = int((sync_dir / "worker.pid").read_text(encoding="utf-8"))
                _wait_for_condition(lambda: not RUNNER._pid_alive(worker_pid))
            finally:
                _kill_recorded_pids(sync_dir / "worker.pid")

    def test_limit_exceeded_reaps_finished_worker_without_launching_pending_chunk(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            out_dir = root / "logs"
            sync_dir = root / "sync"
            sync_dir.mkdir()
            gh_output = root / "github_output.txt"

            fake_xctest = _write_fake_xctest(
                root,
                f"""
import os, sys, time
from pathlib import Path
{_atomic_write_snippet()}
spec = sys.argv[2]
sync_dir = Path({str(sync_dir)!r})
end_at = time.monotonic() + 60.0
if "ChunkTwo" in spec:
    _write_atomic(sync_dir / "chunk2.started", str(os.getpid()))
    sys.exit(0)
print("Test Suite 'Selected tests' started at 2026-12-28 00:00:00.000.", flush=True)
print("Test Case '-[OrbeTests.ChunkOne testDone]' started.", flush=True)
_write_atomic(sync_dir / "chunk1.pid", str(os.getpid()))
while not (sync_dir / "allow.exit").exists() and time.monotonic() < end_at:
    time.sleep(0.01)
print("Test Case '-[OrbeTests.ChunkOne testDone]' passed (0.100 seconds).", flush=True)
print("Test Suite 'Selected tests' passed at 2026-12-28 00:00:00.100.", flush=True)
print("\\t Executed 1 test, with 0 failures (0 unexpected) in 0.100 (0.105) seconds", flush=True)
""",
            )
            chunks = [
                RUNNER.TestChunk(1, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.ChunkOne",), 1, 1),
                RUNNER.TestChunk(2, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.ChunkTwo",), 1, 1),
            ]

            clock = [0.0]
            step = [0]
            released = [False]
            sampled_pids = []

            def fake_monotonic() -> float:
                # 最初の poll 時刻（now >= next_poll_at）の直前（reap_finished 通過後）に chunk1 を完了させる。
                if clock[0] >= 120.0 and not released[0]:
                    released[0] = True
                    chunk1_pid = int((sync_dir / "chunk1.pid").read_text(encoding="utf-8"))
                    (sync_dir / "allow.exit").write_text("1", encoding="utf-8")
                    if hasattr(os, "waitid") and hasattr(os, "WNOWAIT"):
                        _wait_for_condition(
                            lambda: os.waitid(
                                os.P_PID,
                                chunk1_pid,
                                os.WEXITED | os.WNOHANG | os.WNOWAIT,
                            )
                            is not None
                        )
                    else:
                        _wait_for_condition(
                            lambda: "Executed 1 test"
                            in (out_dir / "chunks" / "chunk-001.log").read_text(encoding="utf-8")
                        )
                        _wait_for_condition(lambda: _is_exited_or_zombie(chunk1_pid))
                return clock[0]

            def fake_sleep(dt: float) -> None:
                step[0] += 1
                if step[0] == 1:
                    _wait_for_condition(lambda: (sync_dir / "chunk1.pid").exists())
                    clock[0] += 120.0
                else:
                    time.sleep(min(dt, 0.01))
                    clock[0] += dt

            stdout_buf = io.StringIO()
            try:
                rc = RUNNER.run_chunks(
                    chunks,
                    out_dir,
                    str(fake_xctest),
                    workers=1,
                    stall_seconds=300.0,
                    limit_seconds=100.0,
                    poll_seconds=5.0,
                    term_grace_seconds=2.0,
                    watchdog_settle_seconds=0.05,
                    stdout=stdout_buf,
                    monotonic=fake_monotonic,
                    sleep=fake_sleep,
                    sample_fn=lambda pid, *_: sampled_pids.append(pid),
                    github_output=str(gh_output),
                    install_signals=False,
                )

                self.assertEqual(rc, 1)
                self.assertEqual(sampled_pids, [])
                self.assertFalse(
                    (sync_dir / "chunk2.started").exists(),
                    "上限超過時に pending 残があっても新規チャンクを起動しない",
                )
                self.assertEqual(gh_output.read_text(encoding="utf-8"), "stalled=true\n")
                log_text = (out_dir / "swift-test.log").read_text(encoding="utf-8")
                self.assertIn("最後に始まったテスト: 無し。", log_text)
                self.assertIn("最後に始まったテスト: 無し。", stdout_buf.getvalue())
                events = FLAKY.parse_test_log(log_text)
                self.assertEqual(len(events), 1)
                self.assertEqual(events[0].kind, "stall")
                self.assertEqual(events[0].test, "無し")
            finally:
                _kill_recorded_pids(sync_dir / "chunk1.pid", sync_dir / "chunk2.started")

    def test_stall_path_protects_io_errors_and_finally_reaps_workers_on_unexpected_exception(
        self,
    ) -> None:
        class BrokenOnErrorStream:
            def __init__(self) -> None:
                self.chunks = []

            def write(self, text: str) -> int:
                if "::error::" in text:
                    raise BrokenPipeError("broken pipe on stall annotation")
                self.chunks.append(text)
                return len(text)

            def flush(self) -> None:
                pass

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sync_dir = root / "sync"
            sync_dir.mkdir()
            unwritable_gh_out = root / "gh_out_dir"
            unwritable_gh_out.mkdir()

            fake_xctest = _write_fake_xctest(
                root,
                f"""
import os, subprocess, sys, time
from pathlib import Path
{_atomic_write_snippet()}
sync_dir = Path({str(sync_dir)!r})
end_at = time.monotonic() + 60.0
child = subprocess.Popen(
    [sys.executable, "-c", "import time; time.sleep(60)"],
    start_new_session=True,
)
print("Test Suite 'Selected tests' started at 2026-12-28 00:00:00.000.", flush=True)
print("Test Case '-[OrbeTests.StallIo testWait]' started.", flush=True)
_write_atomic(sync_dir / "worker.pid", str(os.getpid()))
_write_atomic(sync_dir / "child.pid", str(child.pid))
while time.monotonic() < end_at:
    time.sleep(0.1)
""",
            )
            chunks = [
                RUNNER.TestChunk(1, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.StallIo",), 1, 1)
            ]

            # (1) ストール経路内の OSError（GITHUB_OUTPUT 書込失敗・stdout BrokenPipeError）を保護して回収完了する。
            clock = [0.0]
            step = [0]

            def fake_sleep_io(dt: float) -> None:
                step[0] += 1
                if step[0] == 1:
                    _wait_for_condition(
                        lambda: (sync_dir / "worker.pid").exists()
                        and (sync_dir / "child.pid").exists()
                        and "testWait" in (root / "logs-io" / "chunks" / "chunk-001.log").read_text(encoding="utf-8")
                    )
                    clock[0] += 5.0
                elif step[0] == 2:
                    clock[0] += 310.0
                else:
                    time.sleep(min(dt, 0.01))
                    clock[0] += dt

            try:
                rc = RUNNER.run_chunks(
                    chunks,
                    root / "logs-io",
                    str(fake_xctest),
                    workers=1,
                    stall_seconds=300.0,
                    limit_seconds=2400.0,
                    poll_seconds=5.0,
                    term_grace_seconds=0.5,
                    watchdog_settle_seconds=0.05,
                    stdout=BrokenOnErrorStream(),
                    monotonic=lambda: clock[0],
                    sleep=fake_sleep_io,
                    sample_fn=lambda *_args: None,
                    github_output=str(unwritable_gh_out),
                    install_signals=False,
                )
                self.assertEqual(rc, 1)
                worker_pid = int((sync_dir / "worker.pid").read_text(encoding="utf-8"))
                child_pid = int((sync_dir / "child.pid").read_text(encoding="utf-8"))
                _wait_for_condition(lambda: not RUNNER._pid_alive(worker_pid))
                _wait_for_condition(lambda: not RUNNER._pid_alive(child_pid))
            finally:
                _kill_recorded_pids(sync_dir / "worker.pid", sync_dir / "child.pid")

            # (2) ストール経路内で通常例外（RuntimeError）が起きても finally が残存ワーカーと別 PGID 子孫を回収する。
            (sync_dir / "worker.pid").unlink(missing_ok=True)
            (sync_dir / "child.pid").unlink(missing_ok=True)
            clock2 = [0.0]
            step2 = [0]

            def fake_sleep_exc(dt: float) -> None:
                step2[0] += 1
                if step2[0] == 1:
                    _wait_for_condition(
                        lambda: (sync_dir / "worker.pid").exists()
                        and (sync_dir / "child.pid").exists()
                        and "testWait" in (root / "logs-exc" / "chunks" / "chunk-001.log").read_text(encoding="utf-8")
                    )
                    clock2[0] += 5.0
                elif step2[0] == 2:
                    clock2[0] += 310.0
                else:
                    time.sleep(min(dt, 0.01))
                    clock2[0] += dt

            def exploding_sample(*_args) -> None:
                raise RuntimeError("unexpected sample failure")

            try:
                with self.assertRaisesRegex(RuntimeError, "unexpected sample failure"):
                    RUNNER.run_chunks(
                        chunks,
                        root / "logs-exc",
                        str(fake_xctest),
                        workers=1,
                        stall_seconds=300.0,
                        limit_seconds=2400.0,
                        poll_seconds=5.0,
                        term_grace_seconds=0.5,
                        watchdog_settle_seconds=0.05,
                        stdout=io.StringIO(),
                        monotonic=lambda: clock2[0],
                        sleep=fake_sleep_exc,
                        sample_fn=exploding_sample,
                        github_output="",
                        install_signals=False,
                    )
                worker_pid2 = int((sync_dir / "worker.pid").read_text(encoding="utf-8"))
                child_pid2 = int((sync_dir / "child.pid").read_text(encoding="utf-8"))
                _wait_for_condition(lambda: not RUNNER._pid_alive(worker_pid2))
                _wait_for_condition(lambda: not RUNNER._pid_alive(child_pid2))
            finally:
                _kill_recorded_pids(sync_dir / "worker.pid", sync_dir / "child.pid")

    def test_terminate_workers_recollects_descendants_spawned_during_sample(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            out_dir = root / "logs"
            sync_dir = root / "sync"
            sync_dir.mkdir()

            fake_xctest = _write_fake_xctest(
                root,
                f"""
import os, subprocess, sys, time
from pathlib import Path
{_atomic_write_snippet()}
spec = sys.argv[2]
sync_dir = Path({str(sync_dir)!r})
end_at = time.monotonic() + 60.0
print("Test Suite 'Selected tests' started at 2026-12-28 00:00:00.000.", flush=True)
if "HangClass" in spec:
    print("Test Case '-[OrbeTests.HangClass testStuck]' started.", flush=True)
    _write_atomic(sync_dir / "hang.pid", str(os.getpid()))
    while time.monotonic() < end_at:
        time.sleep(0.1)
else:
    print("Test Case '-[OrbeTests.SiblingClass testActive]' started.", flush=True)
    _write_atomic(sync_dir / "sibling.pid", str(os.getpid()))
    tick = sync_dir / "grow.tick"
    seen = ""
    spawned = False
    while time.monotonic() < end_at:
        if tick.exists():
            val = tick.read_text(encoding="utf-8")
            if val != seen:
                seen = val
                print(f"progress {{val}}", flush=True)
        if not spawned and (sync_dir / "spawn.late").exists():
            spawned = True
            late = subprocess.Popen(
                [sys.executable, "-c", "import time; time.sleep(60)"],
                start_new_session=True,
            )
            _write_atomic(sync_dir / "late_child.pid", str(late.pid))
        time.sleep(0.01)
""",
            )
            chunks = [
                RUNNER.TestChunk(1, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.HangClass",), 1, 1),
                RUNNER.TestChunk(2, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.SiblingClass",), 1, 1),
            ]

            clock = [0.0]
            step = [0]

            def fake_sleep(dt: float) -> None:
                step[0] += 1
                if step[0] == 1:
                    _wait_for_condition(
                        lambda: (sync_dir / "hang.pid").exists()
                        and (sync_dir / "sibling.pid").exists()
                    )
                    clock[0] += 5.0
                elif step[0] == 2:
                    before = (out_dir / "chunks" / "chunk-002.log").stat().st_size
                    (sync_dir / "grow.tick").write_text("1", encoding="utf-8")
                    _wait_for_condition(
                        lambda: (out_dir / "chunks" / "chunk-002.log").stat().st_size > before
                    )
                    clock[0] += 200.0
                elif step[0] == 3:
                    clock[0] += 105.0
                else:
                    time.sleep(min(dt, 0.01))
                    clock[0] += dt

            def fake_sample(pid: int, _out_dir: Path, stdout: io.StringIO) -> None:
                # sample 採取中に兄弟ワーカーが別 PGID の子プロセスを新規起動した状況を再現する。
                (sync_dir / "spawn.late").write_text("1", encoding="utf-8")
                _wait_for_condition(lambda: (sync_dir / "late_child.pid").exists())
                stdout.write(f"::group::sample {pid}\nsampled\n::endgroup::\n")

            try:
                rc = RUNNER.run_chunks(
                    chunks,
                    out_dir,
                    str(fake_xctest),
                    workers=2,
                    stall_seconds=300.0,
                    limit_seconds=2400.0,
                    poll_seconds=5.0,
                    term_grace_seconds=0.5,
                    watchdog_settle_seconds=0.05,
                    stdout=io.StringIO(),
                    monotonic=lambda: clock[0],
                    sleep=fake_sleep,
                    sample_fn=fake_sample,
                    github_output="",
                    install_signals=False,
                )
                self.assertEqual(rc, 1)
                late_child_pid = int((sync_dir / "late_child.pid").read_text(encoding="utf-8"))
                _wait_for_condition(lambda: not RUNNER._pid_alive(late_child_pid))
            finally:
                _kill_recorded_pids(
                    sync_dir / "hang.pid",
                    sync_dir / "sibling.pid",
                    sync_dir / "late_child.pid",
                )

    def test_take_sample_emits_stderr_only_when_output_missing_and_always_closes_group(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            out_dir = Path(tmp)

            # (1) sample 成功で sample ファイル非空なら stderr ノイズを出さず中身だけ出す。
            def fake_success(cmd, **_kwargs):
                if cmd[0] == "ps":
                    return subprocess.CompletedProcess(cmd, 0, stdout="xctest", stderr="")
                sample_file = Path(cmd[-1])
                sample_file.write_text("Call graph:\n  100 main\n", encoding="utf-8")
                return subprocess.CompletedProcess(cmd, 0, stdout="", stderr="Sampling process...\n")

            buf_ok = io.StringIO()
            with mock.patch.object(subprocess, "run", side_effect=fake_success):
                RUNNER.take_sample(12345, out_dir, buf_ok)
            text_ok = buf_ok.getvalue()
            self.assertIn("::group::sample 12345 xctest\n", text_ok)
            self.assertIn("Call graph:\n", text_ok)
            self.assertNotIn("Sampling process", text_ok)
            self.assertTrue(text_ok.endswith("::endgroup::\n"))

            # (2) sample / sudo -n sample とも失敗しファイル未生成なら stderr を ::group:: 内へ出力する。
            def fake_fail(cmd, **_kwargs):
                if cmd[0] == "ps":
                    return subprocess.CompletedProcess(cmd, 0, stdout="xctest", stderr="")
                if cmd[0] == "sample":
                    return subprocess.CompletedProcess(cmd, 1, stdout="", stderr="sample: cannot examine\n")
                return subprocess.CompletedProcess(cmd, 1, stdout="", stderr="sudo: a password is required\n")

            buf_fail = io.StringIO()
            with mock.patch.object(subprocess, "run", side_effect=fake_fail):
                RUNNER.take_sample(54321, out_dir, buf_fail)
            text_fail = buf_fail.getvalue()
            self.assertIn("sample: cannot examine\n", text_fail)
            self.assertIn("sudo: a password is required\n", text_fail)
            self.assertTrue(text_fail.endswith("::endgroup::\n"))

            # (3) OSError 発生時もエラー内容を出力して ::endgroup:: を閉じる。
            def fake_oserror(cmd, **_kwargs):
                if cmd[0] == "ps":
                    return subprocess.CompletedProcess(cmd, 0, stdout="xctest", stderr="")
                raise FileNotFoundError("sample not found")

            buf_err = io.StringIO()
            with mock.patch.object(subprocess, "run", side_effect=fake_oserror):
                RUNNER.take_sample(99999, out_dir, buf_err)
            text_err = buf_err.getvalue()
            self.assertIn("sample 実行に失敗しました", text_err)
            self.assertTrue(text_err.endswith("::endgroup::\n"))

    def test_timing_wall_seconds_and_single_bundle_compatibility(self) -> None:
        single_log_text = "\n".join(
            [
                "Test Suite 'Selected tests' started at 2026-12-28 00:00:00.000.",
                "Test Case '-[OrbeTests.A testOne]' started.",
                "Test Case '-[OrbeTests.A testOne]' passed (1.000 seconds).",
                "Test Suite 'Selected tests' passed at 2026-12-28 00:00:01.050.",
                "\t Executed 1 test, with 0 failures (0 unexpected) in 1.000 (1.050) seconds",
            ]
        ) + "\n"
        multi_log_text = single_log_text + "\n".join(
            [
                "Test Suite 'Selected tests' started at 2026-12-28 00:00:00.000.",
                "Test Case '-[OrbePathsTests.B testTwo]' started.",
                "Test Case '-[OrbePathsTests.B testTwo]' passed (2.000 seconds).",
                "Test Suite 'Selected tests' passed at 2026-12-28 00:00:02.100.",
                "\t Executed 1 test, with 0 failures (0 unexpected) in 2.000 (2.100) seconds",
            ]
        ) + "\n"

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            single_path = root / "single.log"
            multi_path = root / "multi.log"
            single_path.write_text(single_log_text, encoding="utf-8")
            multi_path.write_text(multi_log_text, encoding="utf-8")

            # 単一バンドル・--wall-seconds 未指定は従来表記と互換を保つ。
            single_out = "\n".join(TIMING.summary(TIMING.parse(str(single_path))))
            self.assertIn("実時間 1.050 秒）", single_out)
            self.assertNotIn("チャンク延べ実時間", single_out)

            # 複数バンドル連結・--wall-seconds 未指定は延べ実時間と明示する。
            multi_out = "\n".join(TIMING.summary(TIMING.parse(str(multi_path))))
            self.assertIn("チャンク延べ実時間 3.150 秒）", multi_out)

            # --wall-seconds 指定時は実経過時間とチャンク延べ実時間を併記する。
            cli_buf = io.StringIO()
            with mock.patch.object(sys, "stdout", cli_buf):
                rc = TIMING.main(["--wall-seconds", "1.7", str(multi_path)])
            self.assertEqual(rc, 0)
            self.assertIn("- 経過時間: **1.7 秒**（チャンク延べ実時間 3.150 秒）", cli_buf.getvalue())

            # 不正値・比較モード併用は終了コード 2。
            with mock.patch.object(sys, "stderr", io.StringIO()):
                with self.assertRaises(SystemExit) as neg_ctx:
                    TIMING.main(["--wall-seconds", "-1", str(single_path)])
                self.assertEqual(neg_ctx.exception.code, 2)
                with self.assertRaises(SystemExit) as cmp_ctx:
                    TIMING.main(["--wall-seconds", "1.0", str(single_path), str(multi_path)])
                self.assertEqual(cmp_ctx.exception.code, 2)

    def test_worker_has_exited_ignores_cld_stopped_from_waitid(self) -> None:
        if not (hasattr(os, "waitid") and hasattr(os, "WNOWAIT")):
            self.skipTest("os.waitid が利用できない環境")

        fake_proc = mock.Mock(spec=subprocess.Popen)
        fake_proc.returncode = None
        fake_proc.pid = 42424

        stopped_code = getattr(os, "CLD_STOPPED", 5)
        stopped_res = mock.Mock(si_code=stopped_code)
        with mock.patch.object(os, "waitid", return_value=stopped_res):
            self.assertFalse(RUNNER._worker_has_exited(fake_proc))

        with mock.patch.object(os, "waitid", return_value=None):
            self.assertFalse(RUNNER._worker_has_exited(fake_proc))

        for name in ("CLD_EXITED", "CLD_KILLED", "CLD_DUMPED"):
            code = getattr(os, name, None)
            if code is None:
                continue
            with mock.patch.object(os, "waitid", return_value=mock.Mock(si_code=code)):
                self.assertTrue(RUNNER._worker_has_exited(fake_proc))

    def test_finally_kills_detached_descendants_even_on_secondary_exception_during_cleanup(
        self,
    ) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            sync_dir = root / "sync"
            sync_dir.mkdir()

            fake_xctest = _write_fake_xctest(
                root,
                f"""
import os, subprocess, sys, time
from pathlib import Path
{_atomic_write_snippet()}
sync_dir = Path({str(sync_dir)!r})
end_at = time.monotonic() + 60.0
child = subprocess.Popen(
    [sys.executable, "-c", "import time; time.sleep(60)"],
    start_new_session=True,
)
_write_atomic(sync_dir / "worker.pid", str(os.getpid()))
_write_atomic(sync_dir / "child.pid", str(child.pid))
while time.monotonic() < end_at:
    time.sleep(0.1)
""",
            )
            chunks = [
                RUNNER.TestChunk(1, root / "OrbeTests.xctest", "OrbeTests", ("OrbeTests.Cleanup",), 1, 1)
            ]

            def fail_in_loop(_dt: float) -> None:
                _wait_for_condition(
                    lambda: (sync_dir / "worker.pid").exists()
                    and (sync_dir / "child.pid").exists()
                )
                raise RuntimeError("primary loop failure")

            def fail_in_terminate(*_args, **_kwargs) -> None:
                raise KeyboardInterrupt("secondary cleanup interrupt")

            try:
                with mock.patch.object(RUNNER, "terminate_workers", side_effect=fail_in_terminate):
                    with self.assertRaisesRegex(RuntimeError, "primary loop failure"):
                        RUNNER.run_chunks(
                            chunks,
                            root / "logs-double-exc",
                            str(fake_xctest),
                            workers=1,
                            poll_seconds=5.0,
                            term_grace_seconds=0.5,
                            watchdog_settle_seconds=0.05,
                            stdout=io.StringIO(),
                            sleep=fail_in_loop,
                            sample_fn=lambda *_args: None,
                            github_output="",
                            install_signals=False,
                        )
                worker_pid = int((sync_dir / "worker.pid").read_text(encoding="utf-8"))
                child_pid = int((sync_dir / "child.pid").read_text(encoding="utf-8"))
                _wait_for_condition(lambda: not RUNNER._pid_alive(worker_pid))
                _wait_for_condition(lambda: not RUNNER._pid_alive(child_pid))
            finally:
                _kill_recorded_pids(sync_dir / "worker.pid", sync_dir / "child.pid")

    def test_parse_args_respects_env_var_and_cli_override(self) -> None:
        with mock.patch.dict(os.environ, {"ORBE_CI_TEST_WORKERS": "3"}, clear=False):
            args_env = RUNNER.parse_args(["/tmp/out"])
            self.assertEqual(args_env.workers, 3)
            args_cli = RUNNER.parse_args(["/tmp/out", "--workers", "4"])
            self.assertEqual(args_cli.workers, 4)


if __name__ == "__main__":
    unittest.main()
