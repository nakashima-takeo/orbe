#!/usr/bin/env python3
"""scripts/ci-flaky-report.py のログ解析・試行分類・flaky 集計の契約テスト。"""

import importlib.util
from pathlib import Path
import sys
import threading
import unittest
from unittest import mock
from urllib.parse import parse_qs, urlsplit

SCRIPT_PATH = Path(__file__).resolve().parent / "ci-flaky-report.py"
SPEC = importlib.util.spec_from_file_location("ci_flaky_report", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
REPORT = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = REPORT
SPEC.loader.exec_module(REPORT)


class ParseTestLogTests(unittest.TestCase):
    def test_multi_bundle_crash_and_explicit_failure(self) -> None:
        log = "\n".join(
            [
                "2026-12-27T01:00:00.000Z Test Suite 'All tests' started at 2026-12-27 01:00:00.000.",
                "2026-12-27T01:00:00.100Z Test Case '-[OrbePathsTests.PathTests testOk]' started.",
                "2026-12-27T01:00:00.200Z Test Case '-[OrbePathsTests.PathTests testOk]' passed (0.100 seconds).",
                "2026-12-27T01:00:00.300Z Test Suite 'All tests' passed at 2026-12-27 01:00:00.300.",
                "2026-12-27T01:00:00.301Z \t Executed 1 test, with 0 failures (0 unexpected) in 0.100 (0.101) seconds",
                "2026-12-27T01:00:01.000Z Test Suite 'All tests' started at 2026-12-27 01:00:01.000.",
                "2026-12-27T01:00:01.100Z Test Case '-[OrbeTests.AlphaTests testAssert]' started.",
                "2026-12-27T01:00:01.150Z /repo/Tests/AlphaTests.swift:42: error: -[OrbeTests.AlphaTests testAssert] : XCTAssertEqual failed: (\"1\") is not equal to (\"2\")",
                "2026-12-27T01:00:01.200Z Test Case '-[OrbeTests.AlphaTests testAssert]' failed (0.100 seconds).",
                "2026-12-27T01:00:01.300Z Test Case '-[OrbeTests.PullRequestStateTests testCrash]' started.",
                "2026-12-27T01:00:01.350Z Fatal error: Index out of range",
                "2026-12-27T01:00:01.400Z 'OrbeTests' exited with unexpected signal code 4.",
            ]
        )

        events = REPORT.parse_test_log(log)

        self.assertEqual(len(events), 2)
        self.assertEqual(events[0].test, "OrbeTests.AlphaTests.testAssert")
        self.assertEqual(events[0].kind, "fail")
        self.assertIn("XCTAssertEqual failed", events[0].summary)
        self.assertEqual(events[1].test, "OrbeTests.PullRequestStateTests.testCrash")
        self.assertEqual(events[1].kind, "crash")
        self.assertIn("Fatal error: Index out of range", events[1].summary)
        self.assertIn("exited with unexpected signal code 4.", events[1].summary)

    def test_crash_signal_without_fatal_line_matches_swiftpm_and_uppercase_formats(self) -> None:
        for signal_line, expected in [
            (
                "2026-12-27T01:00:01.400Z 'OrbeTests' exited with unexpected signal code 11.",
                "exited with unexpected signal code 11.",
            ),
            (
                "2026-12-27T01:00:01.400Z Exited with signal code 6",
                "Exited with signal code 6",
            ),
        ]:
            log = "\n".join(
                [
                    "2026-12-27T01:00:00.000Z Test Suite 'All tests' started at 2026-12-27 01:00:00.000.",
                    "2026-12-27T01:00:00.100Z Test Case '-[OrbeTests.CrashTests testSig]' started.",
                    signal_line,
                ]
            )
            events = REPORT.parse_test_log(log)
            self.assertEqual(len(events), 1)
            self.assertEqual(events[0].kind, "crash")
            self.assertEqual(events[0].summary, expected)

    def test_stall_line_reports_stall_without_duplicate_crash(self) -> None:
        log = "\n".join(
            [
                "2026-12-27T01:00:00.000Z Test Suite 'All tests' started at 2026-12-27 01:00:00.000.",
                "2026-12-27T01:00:00.100Z Test Case '-[OrbeTests.HangTests testSlow]' started.",
                "2026-12-27T01:05:00.100Z ::error::テストの出力が 300 秒伸びない（開始から 305 秒）。最後に始まったテスト: -[OrbeTests.HangTests testSlow]。配下のプロセスに sample をかけて終わらせる。",
            ]
        )

        events = REPORT.parse_test_log(log)

        self.assertEqual(len(events), 1)
        self.assertEqual(events[0].test, "OrbeTests.HangTests.testSlow")
        self.assertEqual(events[0].kind, "stall")
        self.assertIn("300 秒伸びない", events[0].summary)

    def test_github_actions_rewritten_error_annotation_reports_stall(self) -> None:
        log = "\n".join(
            [
                "2026-12-27T01:00:00.000Z Test Suite 'All tests' started at 2026-12-27 01:00:00.000.",
                "2026-12-27T01:00:00.100Z Test Case '-[OrbeTests.HangTests testSlow]' started.",
                "2026-12-27T01:05:00.100Z ##[error]テストの出力が 300 秒伸びない（開始から 305 秒）。最後に始まったテスト: -[OrbeTests.HangTests testSlow]。配下のプロセスに sample をかけて終わらせる。",
            ]
        )

        events = REPORT.parse_test_log(log)

        self.assertEqual(len(events), 1)
        self.assertEqual(events[0].test, "OrbeTests.HangTests.testSlow")
        self.assertEqual(events[0].kind, "stall")
        self.assertEqual(events[0].summary, "テストの出力が 300 秒伸びない（開始から 305 秒）")

    def test_stall_line_without_japanese_period_still_extracts_reason(self) -> None:
        log = "\n".join(
            [
                "2026-12-27T01:00:00.000Z Test Suite 'All tests' started at 2026-12-27 01:00:00.000.",
                "2026-12-27T01:00:00.100Z Test Case '-[OrbeTests.HangTests testSlow]' started.",
                "2026-12-27T01:05:00.100Z ##[error]無出力打切り 最後に始まったテスト: -[OrbeTests.HangTests testSlow]",
            ]
        )

        events = REPORT.parse_test_log(log)

        self.assertEqual(len(events), 1)
        self.assertEqual(events[0].test, "OrbeTests.HangTests.testSlow")
        self.assertEqual(events[0].summary, "無出力打切り")

    def test_strip_terminal_controls_removes_ecma48_and_c0_c1_sequences(self) -> None:
        raw = (
            "\x1b]52;c;SGVsbG8=\x07"
            "\x1b]0;EvilTitle\x1b\\"
            "\x1b[?25l"
            "\x1bP1$r0m\x1b\\"
            "\x1b_APC\x1b\\"
            "\x1b(B"
            "\x1b(0"
            "\x1b#8"
            "\x1b7"
            "\x1b8"
            "\x1bc"
            "safe\x85\x9b31mText\x00\x07\x7f\x9f"
        )
        self.assertEqual(REPORT.strip_terminal_controls(raw), "safeText")


class ClassifyAndCollectTests(unittest.TestCase):
    def test_classify_attempt_separates_all_failure_categories(self) -> None:
        self.assertEqual(
            REPORT.classify_attempt(
                "cancelled",
                [{"name": "build-test", "conclusion": "cancelled", "steps": []}],
            ),
            ("cancelled", None),
        )
        self.assertEqual(
            REPORT.classify_attempt(
                "failure",
                [
                    {
                        "name": "build-test",
                        "id": 10,
                        "conclusion": "cancelled",
                        "steps": [
                            {"name": "build (incl. tests)", "number": 2, "conclusion": "success"},
                            {"name": "test", "number": 3, "conclusion": "cancelled"},
                        ],
                    }
                ],
            ),
            ("cancelled", None),
        )
        self.assertEqual(
            REPORT.classify_attempt(
                "failure",
                [{"name": "build-test", "id": 11, "conclusion": "failure", "steps": []}],
            ),
            ("runner_acquisition", None),
        )
        self.assertEqual(
            REPORT.classify_attempt(
                "failure",
                [
                    {
                        "name": "build-test",
                        "id": 12,
                        "conclusion": "failure",
                        "steps": [
                            {"name": "checkout", "number": 1, "conclusion": "failure"},
                            {"name": "build (incl. tests)", "number": 2, "conclusion": "skipped"},
                        ],
                    }
                ],
            ),
            ("setup_failure", None),
        )
        self.assertEqual(
            REPORT.classify_attempt(
                "failure",
                [
                    {
                        "name": "build-test",
                        "id": 13,
                        "conclusion": "failure",
                        "steps": [
                            {"name": "build (incl. tests)", "number": 2, "conclusion": "failure"},
                            {"name": "test", "number": 3, "conclusion": "skipped"},
                        ],
                    }
                ],
            ),
            ("build_failure", None),
        )
        self.assertEqual(
            REPORT.classify_attempt(
                "failure",
                [
                    {
                        "name": "build-test",
                        "id": 14,
                        "conclusion": "failure",
                        "steps": [
                            {"name": "build (incl. tests)", "number": 2, "conclusion": "success"},
                            {"name": "test", "number": 3, "conclusion": "failure"},
                        ],
                    },
                    {"name": "lint-format", "id": 15, "conclusion": "failure", "steps": []},
                ],
            ),
            ("test_failure", 14),
        )
        self.assertEqual(
            REPORT.classify_attempt(
                "failure",
                [
                    {
                        "name": "build-test",
                        "id": 16,
                        "conclusion": "success",
                        "steps": [
                            {"name": "build (incl. tests)", "number": 2, "conclusion": "success"},
                            {"name": "test", "number": 3, "conclusion": "success"},
                        ],
                    },
                    {"name": "lint-format", "id": 17, "conclusion": "failure", "steps": []},
                ],
            ),
            ("lint_format", None),
        )

    def test_collect_target_attempts_includes_prior_attempts_for_reruns(self) -> None:
        runs = [
            {"id": 1, "conclusion": "success", "run_attempt": 1},
            {"id": 2, "conclusion": "cancelled", "run_attempt": 1},
            {"id": 3, "conclusion": "success", "run_attempt": 3},
            {"id": 4, "conclusion": "cancelled", "run_attempt": 2},
            {"id": 5, "conclusion": "failure", "run_attempt": 2},
        ]

        targets = [(r["id"], attempt) for r, attempt in REPORT.collect_target_attempts(runs)]

        self.assertEqual(targets, [(3, 1), (3, 2), (4, 1), (5, 1), (5, 2)])


class BuildReportTests(unittest.TestCase):
    def test_ranks_flaky_candidates_and_separates_single_pr_failures(self) -> None:
        runs = [
            {"id": 1, "conclusion": "success", "run_attempt": 2},
            {"id": 2, "conclusion": "failure", "run_attempt": 1},
            {"id": 3, "conclusion": "cancelled", "run_attempt": 1},
            {"id": 4, "conclusion": "failure", "run_attempt": 1},
            {"id": 5, "conclusion": "failure", "run_attempt": 1},
            {"id": 6, "conclusion": "failure", "run_attempt": 1},
            {"id": 7, "conclusion": "success", "run_attempt": 2},
        ]
        attempts = [
            REPORT.AttemptRecord(
                run_id=1,
                attempt=1,
                branch="feat/a",
                occurred_at="2026-12-27T02:00:00Z",
                category="test_failure",
                test_job_id=101,
                rerun_passed=True,
                events=[REPORT.TestFailureEvent("OrbeTests.A.testRerun", "fail", "err1")],
            ),
            REPORT.AttemptRecord(
                run_id=2,
                attempt=1,
                branch="main",
                occurred_at="2026-12-27T03:00:00Z",
                category="test_failure",
                test_job_id=102,
                events=[
                    REPORT.TestFailureEvent("OrbeTests.A.testRerun", "fail", "err2"),
                    REPORT.TestFailureEvent("OrbeTests.B.testMain", "fail", "err-main"),
                ],
            ),
            REPORT.AttemptRecord(
                run_id=4,
                attempt=1,
                branch="feat/b",
                occurred_at="2026-12-27T04:00:00Z",
                category="test_failure",
                test_job_id=104,
                events=[
                    REPORT.TestFailureEvent("OrbeTests.C.testCrash", "crash", "Fatal error"),
                    REPORT.TestFailureEvent("OrbeTests.D.testSinglePR", "fail", "pr-bug-1"),
                ],
            ),
            REPORT.AttemptRecord(
                run_id=6,
                attempt=1,
                branch="feat/b",
                occurred_at="2026-12-27T04:30:00Z",
                category="test_failure",
                test_job_id=106,
                events=[
                    REPORT.TestFailureEvent("OrbeTests.D.testSinglePR", "fail", "pr-bug-2"),
                    # 同一試行・同種別の重複イベントは概要件数・詳細件数ともに 1 件へ集約される
                    REPORT.TestFailureEvent("OrbeTests.D.testSinglePR", "fail", "pr-bug-2-dup"),
                ],
            ),
            REPORT.AttemptRecord(
                run_id=5,
                attempt=1,
                branch="feat/c",
                occurred_at="2026-12-27T05:00:00Z",
                category="test_failure",
                test_job_id=105,
                log_unavailable=True,
            ),
            REPORT.AttemptRecord(
                run_id=5,
                attempt=2,
                branch="feat/c",
                occurred_at="2026-12-27T05:10:00Z",
                category="runner_acquisition",
            ),
            REPORT.AttemptRecord(
                run_id=7,
                attempt=1,
                branch="feat/d",
                occurred_at="2026-12-27T05:20:00Z",
                category="other_non_failure",
            ),
        ]

        report = REPORT.build_report("o/r", "ci.yml", None, runs, attempts)

        flaky_section, single_section = report.split("## 3. 単一 PR 失敗（参考）")
        self.assertIn("| ログ取得不可 | 1 |", report)
        self.assertIn("| 試行: ランナー確保失敗 | 1 |", report)
        self.assertIn("| 試行: その他非失敗 | 1 |", report)
        self.assertIn("通常失敗 5 / クラッシュ 1 / ハング 0", report)
        self.assertIn("`OrbeTests.A.testRerun`", flaky_section)
        self.assertIn("`OrbeTests.B.testMain`", flaky_section)
        self.assertIn("`OrbeTests.C.testCrash`", flaky_section)
        self.assertNotIn("`OrbeTests.D.testSinglePR`", flaky_section)
        self.assertIn("| `OrbeTests.D.testSinglePR` | 2 | `feat/b` |", single_section)
        self.assertLess(
            flaky_section.index("`OrbeTests.A.testRerun`"),
            flaky_section.index("`OrbeTests.B.testMain`"),
            "失敗回数が多いテストが先頭に来る",
        )
        self.assertLess(
            flaky_section.index("`OrbeTests.B.testMain`"),
            flaky_section.index("`OrbeTests.C.testCrash`"),
            "同回数では main 根拠スコアが高いテストが先に来る",
        )

    def test_build_report_escapes_markdown_html_and_terminal_controls_after_truncation(self) -> None:
        long_summary = "a" * 94 + "|</details><span class='x'>\x1b]52;c;xx\x07"
        truncated = REPORT.truncate_summary(long_summary)
        self.assertEqual(truncated, "a" * 94 + "|…")
        runs = [{"id": 1, "conclusion": "failure", "run_attempt": 1}]
        attempts = [
            REPORT.AttemptRecord(
                run_id=1,
                attempt=1,
                branch="feat/`pipe|branch\x85",
                occurred_at="2026-12-27T06:00:00Z",
                category="test_failure",
                test_job_id=201,
                events=[
                    REPORT.TestFailureEvent(
                        "OrbeTests.X.testEscape",
                        "fail",
                        REPORT.truncate_summary(
                            "expected Optional<Int> | </details> \x1b[?25l`code`"
                        ),
                    ),
                    REPORT.TestFailureEvent(
                        "OrbeTests.Y.testTruncated",
                        "fail",
                        truncated,
                    ),
                ],
            )
        ]

        report = REPORT.build_report("o/r", "ci.yml", "feat|branch", runs, attempts)

        self.assertNotIn("\x1b", report)
        self.assertNotIn("\x85", report)
        self.assertIn("- ブランチ絞り込み: `feat|branch`", report)
        self.assertIn("| ``feat/`pipe\\|branch`` |", report)
        self.assertIn("Optional&lt;Int&gt; &#124; &lt;/details&gt; `code`", report)
        self.assertIn("a" * 94 + "&#124;…", report)

    def test_format_code_cell_uses_dynamic_commonmark_code_spans(self) -> None:
        self.assertEqual(REPORT.format_code_cell(""), "")
        self.assertEqual(REPORT.format_code_cell(" \t\n\x1b[31m "), "")
        self.assertEqual(REPORT.format_code_cell("OrbeTests.A.testOk"), "`OrbeTests.A.testOk`")
        self.assertEqual(REPORT.format_code_cell("feat/`a`"), "`` feat/`a` ``")
        self.assertEqual(REPORT.format_code_cell("`lead"), "`` `lead ``")
        self.assertEqual(REPORT.format_code_cell("a``b"), "```a``b```")
        self.assertEqual(REPORT.format_code_cell("``edge``"), "``` ``edge`` ```")
        self.assertEqual(REPORT.format_code_cell("a|b"), "`a\\|b`")
        self.assertEqual(REPORT.format_code_cell("a\\|b"), "`a\\\\|b`")
        self.assertEqual(REPORT.format_code_cell("a|b", in_table=False), "`a|b`")
        self.assertEqual(
            REPORT.format_code_cell(
                "t|[link](https://example.com) www.example.com user@example.com _x_ *y* ~z~\\"
            ),
            "`t\\|[link](https://example.com) www.example.com user@example.com _x_ *y* ~z~\\`",
        )
        self.assertEqual(
            REPORT.format_code_cell(
                "`https://example.com` www.example.com user@example.com | _x_ *y*"
            ),
            "`` `https://example.com` www.example.com user@example.com \\| _x_ *y* ``",
        )


class _GatedExecutor(REPORT.ThreadPoolExecutor):
    def __init__(self, gate: threading.Event, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self._gate = gate

    def shutdown(self, wait: bool = True, *, cancel_futures: bool = False) -> None:
        super().shutdown(wait=False, cancel_futures=cancel_futures)
        self._gate.set()
        if wait:
            super().shutdown(wait=True, cancel_futures=cancel_futures)


class PaginationAndConcurrencyTests(unittest.TestCase):
    def test_fetch_completed_runs_keeps_fixed_per_page_and_deduplicates_across_pages(self) -> None:
        # GitHub REST API と同じ (page - 1) * per_page オフセットで返し、ページ 2 取得前に
        # 新規 run が 2 件先頭へ割り込んだ境界重複（id 902, 901 の再出現）も再現する。
        base_runs = [{"id": i} for i in range(1000, 750, -1)]
        shifted_runs = [{"id": 1002}, {"id": 1001}] + base_runs

        for limit in (105, 150, 200):
            requested_per_pages = []

            def fake_gh_api_json(endpoint: str):
                params = parse_qs(urlsplit(endpoint).query)
                per_page = int(params["per_page"][0])
                page = int(params["page"][0])
                requested_per_pages.append(per_page)
                source = base_runs if page == 1 else shifted_runs
                start = (page - 1) * per_page
                return {"workflow_runs": source[start : start + per_page]}

            with mock.patch.object(REPORT, "gh_api_json", side_effect=fake_gh_api_json):
                runs = REPORT.fetch_completed_runs("o/r", "ci.yml", limit, None)

            self.assertEqual(len(runs), limit, f"limit={limit}")
            self.assertEqual(len({r["id"] for r in runs}), limit, f"limit={limit}")
            self.assertEqual([r["id"] for r in runs[:3]], [1000, 999, 998])
            self.assertEqual([r["id"] for r in runs[-3:]], [1000 - limit + 3, 1000 - limit + 2, 1000 - limit + 1])
            self.assertTrue(all(pp == 100 for pp in requested_per_pages))

    def test_analyze_cancels_pending_futures_on_error_and_preserves_submission_order(self) -> None:
        runs = [
            {"id": i, "conclusion": "failure", "run_attempt": 1, "head_sha": f"s{i}", "head_branch": "main"}
            for i in range(1, 7)
        ]
        started_details = []
        detail_gate = threading.Event()

        def failing_detail(repo: str, run, attempt: int):
            run_id = int(run["id"])
            started_details.append(run_id)
            if run_id == 1:
                raise REPORT.GitHubAPIError("rate limited", status_code=429)
            detail_gate.wait(timeout=5)
            return (run_id, attempt, "failure", "2026-12-27T01:00:00Z", [])

        args = REPORT.parse_args(["--repo", "o/r", "--limit", "6", "--workers", "1"])
        with mock.patch.object(REPORT, "fetch_completed_runs", return_value=runs):
            with mock.patch.object(
                REPORT,
                "ThreadPoolExecutor",
                side_effect=lambda *a, **kw: _GatedExecutor(detail_gate, *a, **kw),
            ):
                with mock.patch.object(REPORT, "fetch_attempt_detail", side_effect=failing_detail):
                    with self.assertRaises(REPORT.GitHubAPIError):
                        REPORT.analyze(args)
        self.assertLessEqual(
            len(started_details), 2, "試行詳細取得のエラー後は未着手の後続 future をキャンセルする"
        )

        # ログ並列取得プールでもエラー発生時に未着手の後続 future をキャンセルする
        started_logs = []
        log_gate = threading.Event()
        log_pool_gates = iter([threading.Event(), log_gate])

        def ok_detail(repo: str, run, attempt: int):
            run_id = int(run["id"])
            jobs = [
                {
                    "name": "build-test",
                    "id": 100 + run_id,
                    "conclusion": "failure",
                    "steps": [
                        {"name": "build (incl. tests)", "number": 1, "conclusion": "success"},
                        {"name": "test", "number": 2, "conclusion": "failure"},
                    ],
                }
            ]
            return (run_id, attempt, "failure", "2026-12-27T01:00:00Z", jobs)

        def failing_log(repo: str, job_id: int):
            started_logs.append(job_id)
            if job_id == 101:
                raise REPORT.GitHubAPIError("rate limited", status_code=429)
            log_gate.wait(timeout=5)
            return (job_id, "")

        with mock.patch.object(REPORT, "fetch_completed_runs", return_value=runs):
            with mock.patch.object(
                REPORT,
                "ThreadPoolExecutor",
                side_effect=lambda *a, **kw: _GatedExecutor(next(log_pool_gates), *a, **kw),
            ):
                with mock.patch.object(REPORT, "fetch_attempt_detail", side_effect=ok_detail):
                    with mock.patch.object(REPORT, "fetch_job_log", side_effect=failing_log):
                        with self.assertRaises(REPORT.GitHubAPIError):
                            REPORT.analyze(args)
        self.assertLessEqual(
            len(started_logs), 2, "ログ取得のエラー後は未着手の後続 future をキャンセルする"
        )

        # 完了順が逆転しても投入順で決定論的に処理される
        same_ts = "2026-12-27T01:00:00Z"
        two_runs = [
            {"id": 10, "conclusion": "failure", "run_attempt": 1, "head_sha": "s10", "head_branch": "main"},
            {"id": 20, "conclusion": "failure", "run_attempt": 1, "head_sha": "s20", "head_branch": "main"},
        ]
        second_done = threading.Event()

        def reversed_detail(repo: str, run, attempt: int):
            run_id = int(run["id"])
            if run_id == 10:
                second_done.wait(timeout=2)
            else:
                second_done.set()
            jobs = [
                {
                    "name": "build-test",
                    "id": run_id * 10,
                    "conclusion": "failure",
                    "steps": [
                        {"name": "build (incl. tests)", "number": 1, "conclusion": "success"},
                        {"name": "test", "number": 2, "conclusion": "failure"},
                    ],
                }
            ]
            return (run_id, attempt, "failure", same_ts, jobs)

        def fake_log(repo: str, job_id: int):
            msg = "from-run-10" if job_id == 100 else "from-run-20"
            return (
                job_id,
                "\n".join(
                    [
                        "2026-12-27T01:00:00.000Z Test Suite 'All tests' started at 2026-12-27 01:00:00.000.",
                        "2026-12-27T01:00:00.100Z Test Case '-[OrbeTests.OrderTests testTie]' started.",
                        f"2026-12-27T01:00:00.200Z /repo/T.swift:1: error: -[OrbeTests.OrderTests testTie] : {msg}",
                        "2026-12-27T01:00:00.300Z Test Case '-[OrbeTests.OrderTests testTie]' failed (0.100 seconds).",
                    ]
                ),
            )

        args2 = REPORT.parse_args(["--repo", "o/r", "--limit", "2", "--workers", "2"])
        with mock.patch.object(REPORT, "fetch_completed_runs", return_value=two_runs):
            with mock.patch.object(REPORT, "fetch_attempt_detail", side_effect=reversed_detail):
                with mock.patch.object(REPORT, "fetch_job_log", side_effect=fake_log):
                    report = REPORT.analyze(args2)
        self.assertIn("from-run-20", report)


if __name__ == "__main__":
    unittest.main()
