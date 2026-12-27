#!/usr/bin/env python3
"""scripts/ci-flaky-report.py のログ解析・試行分類・flaky 集計の契約テスト。"""

import importlib.util
from pathlib import Path
import unittest

SCRIPT_PATH = Path(__file__).resolve().parent / "ci-flaky-report.py"
SPEC = importlib.util.spec_from_file_location("ci_flaky_report", SCRIPT_PATH)
assert SPEC is not None and SPEC.loader is not None
REPORT = importlib.util.module_from_spec(SPEC)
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
                "2026-12-27T01:00:01.400Z Exited with signal code 4",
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
        self.assertIn("Exited with signal code 4", events[1].summary)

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

    @unittest.expectedFailure
    def test_github_actions_rewritten_error_annotation_reports_stall(self) -> None:
        # GitHub Actions のジョブログは `::error::` を `##[error]` へ変換して出力するため、
        # ci-test.sh のハング打切り行を `stall` として認識すべき（現行は `crash` に誤分類されるバグ疑い）。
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
        ]
        attempts = [
            REPORT.AttemptRecord(
                run_id=1,
                attempt=1,
                branch="feat/a",
                head_sha="sha1",
                occurred_at="2026-12-27T02:00:00Z",
                run_conclusion="success",
                attempt_conclusion="failure",
                category="test_failure",
                test_job_id=101,
                rerun_passed=True,
                events=[REPORT.TestFailureEvent("OrbeTests.A.testRerun", "fail", "err1")],
            ),
            REPORT.AttemptRecord(
                run_id=2,
                attempt=1,
                branch="main",
                head_sha="sha2",
                occurred_at="2026-12-27T03:00:00Z",
                run_conclusion="failure",
                attempt_conclusion="failure",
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
                head_sha="sha4",
                occurred_at="2026-12-27T04:00:00Z",
                run_conclusion="failure",
                attempt_conclusion="failure",
                category="test_failure",
                test_job_id=104,
                events=[
                    REPORT.TestFailureEvent("OrbeTests.C.testCrash", "crash", "Fatal error"),
                    REPORT.TestFailureEvent("OrbeTests.D.testSinglePR", "fail", "pr-bug"),
                ],
            ),
            REPORT.AttemptRecord(
                run_id=5,
                attempt=1,
                branch="feat/c",
                head_sha="sha5",
                occurred_at="2026-12-27T05:00:00Z",
                run_conclusion="failure",
                attempt_conclusion="failure",
                category="test_failure",
                test_job_id=105,
                log_unavailable=True,
            ),
            REPORT.AttemptRecord(
                run_id=5,
                attempt=2,
                branch="feat/c",
                head_sha="sha5",
                occurred_at="2026-12-27T05:10:00Z",
                run_conclusion="failure",
                attempt_conclusion="failure",
                category="runner_acquisition",
            ),
        ]

        report = REPORT.build_report("o/r", "ci.yml", None, runs, attempts)

        flaky_section, single_section = report.split("## 3. 単発 PR 失敗（参考）")
        self.assertIn("| ログ取得不可 | 1 |", report)
        self.assertIn("| 試行: ランナー確保失敗 | 1 |", report)
        self.assertIn("`OrbeTests.A.testRerun`", flaky_section)
        self.assertIn("`OrbeTests.B.testMain`", flaky_section)
        self.assertIn("`OrbeTests.C.testCrash`", flaky_section)
        self.assertNotIn("`OrbeTests.D.testSinglePR`", flaky_section)
        self.assertIn("`OrbeTests.D.testSinglePR`", single_section)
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


if __name__ == "__main__":
    unittest.main()
