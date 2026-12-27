#!/usr/bin/env python3
"""GitHub Actions の直近 CI 実行から flaky テスト候補を集計し、Markdown で標準出力へ書き出す。

  python3 scripts/ci-flaky-report.py [--limit 200] [--workflow ci.yml]
                                     [--repo OWNER/REPO] [--branch NAME] [--workers 8]

`gh api` で完了済みのワークフロー実行と再実行前試行を取得し、キャンセル・ランナー確保失敗・
lint-format 失敗・ビルド失敗・セットアップ失敗・テスト失敗を切り分ける。テスト失敗ジョブの
ログはテストバンドル単位の状態機械で全ターゲットを走査し、通常失敗・ハング監視打切り・
途中クラッシュを抽出して flaky 候補を頻度順に一覧化する。

終了コード:
  0: 集計を完了して出力した。
  1: `gh` コマンドの失敗・API レート制限・認証エラーなどの実行時エラー。
  2: CLI 引数の不正。
"""

import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, field
import html
import json
import re
import subprocess
import sys
from typing import Any, Callable, Dict, List, Optional, Sequence, Set, Tuple, TypeVar
from urllib.parse import quote

T = TypeVar("T")

TIMESTAMP_PREFIX = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?Z\s?")
TERMINAL_CONTROL_SEQUENCE = re.compile(
    r"(?:\x1b\]|\x9d)[^\x07\x1b\x9c]*(?:\x07|\x1b\\|\x9c)?"
    r"|(?:\x1b[PX^_]|[\x90\x98\x9e\x9f])[^\x1b\x9c]*(?:\x1b\\|\x9c)?"
    r"|(?:\x1b\[|\x9b)[0-?]*[ -/]*[@-~]"
    r"|\x1b[ -/]*[0-~]"
)
CONTROL_CHARS = re.compile(r"[\x00-\x08\x0b-\x1f\x7f-\x9f]")
CASE_START = re.compile(r"Test Case '-\[([^\s.]+)\.(\S+) (\S+)\]' started\.")
CASE_END = re.compile(
    r"Test Case '-\[([^\s.]+)\.(\S+) (\S+)\]' (passed|failed|skipped) \(([\d.]+) seconds\)"
)
BUNDLE_START = re.compile(r"Test Suite '(?:All tests|Selected tests)' started at")
BUNDLE_END = re.compile(r"Test Suite '(?:All tests|Selected tests)' (?:passed|failed) at")
EXECUTED = re.compile(r"^Executed (\d+) tests?, .* in ([\d.]+) \(([\d.]+)\) seconds")
STALL_LINE = re.compile(
    r"^(?:##\[error\]|::error::)(.*?)最後に始まったテスト:\s*(?:-\[([^\s.]+)\.(\S+) (\S+)\]|([^。\s]+))"
)
XCTEST_ERROR_DETAIL = re.compile(r"error:\s*-\[[^\]]+\]\s*:\s*(.+)$")
CRASH_SIGNAL = re.compile(r"([Ee]xited with (?:unexpected )?signal code \d+.*)")
FATAL_LINE = re.compile(
    r"((?:Fatal error|Precondition failed|Assertion failed):.*)"
)


class GitHubAPIError(RuntimeError):
    """`gh api` 呼び出し失敗。"""

    def __init__(self, message: str, status_code: Optional[int] = None):
        super().__init__(message)
        self.status_code = status_code


@dataclass(frozen=True)
class TestFailureEvent:
    test: str
    kind: str  # "fail" | "crash" | "stall"
    summary: str


@dataclass
class BundleState:
    unfinished: Optional[str] = None
    unfinished_lines: List[str] = field(default_factory=list)
    failed_cases: List[Tuple[str, str]] = field(default_factory=list)
    executed: Optional[int] = None
    stalled: List[Tuple[str, str]] = field(default_factory=list)


@dataclass
class AttemptRecord:
    run_id: int
    attempt: int
    branch: str
    occurred_at: str
    category: str
    test_job_id: Optional[int] = None
    rerun_passed: bool = False
    same_sha_passed: bool = False
    log_unavailable: bool = False
    events: List[TestFailureEvent] = field(default_factory=list)


@dataclass
class TestAggregate:
    test: str
    fail: int = 0
    crash: int = 0
    stall: int = 0
    rerun_passed: int = 0
    same_sha_passed: int = 0
    branches: Set[str] = field(default_factory=set)
    main_count: int = 0
    latest_at: str = ""
    latest_summary: str = ""

    @property
    def total(self) -> int:
        return self.fail + self.crash + self.stall

    @property
    def is_flaky_candidate(self) -> bool:
        return (
            self.rerun_passed > 0
            or self.same_sha_passed > 0
            or self.main_count > 0
            or len(self.branches) >= 2
            or self.crash > 0
            or self.stall > 0
        )

    @property
    def evidence_score(self) -> int:
        multi_branch = len(self.branches) if len(self.branches) >= 2 else 0
        return self.rerun_passed * 4 + self.main_count * 3 + self.same_sha_passed * 2 + multi_branch


def strip_terminal_controls(text: str) -> str:
    return CONTROL_CHARS.sub("", TERMINAL_CONTROL_SEQUENCE.sub("", text))


def strip_log_prefix(line: str) -> str:
    cleaned = TIMESTAMP_PREFIX.sub("", line.rstrip("\r\n"))
    return strip_terminal_controls(cleaned).strip()


def truncate_summary(text: str, limit: int = 96) -> str:
    compact = " ".join(strip_terminal_controls(text).split())
    if len(compact) <= limit:
        return compact
    return compact[: limit - 1] + "…"


def escape_markdown_cell(text: str) -> str:
    cleaned = " ".join(strip_terminal_controls(text).split())
    return html.escape(cleaned, quote=False).replace("|", "&#124;")


BACKTICK_RUN = re.compile(r"`+")


def format_code_cell(text: str, *, in_table: bool = True) -> str:
    cleaned = " ".join(strip_terminal_controls(text).split())
    if not cleaned:
        return ""
    body = cleaned.replace("|", "\\|") if in_table else cleaned
    max_ticks = max((len(m.group(0)) for m in BACKTICK_RUN.finditer(body)), default=0)
    fence = "`" * (max_ticks + 1)
    if body.startswith("`") or body.endswith("`"):
        return f"{fence} {body} {fence}"
    return f"{fence}{body}{fence}"


def extract_fail_summary(lines: List[str]) -> str:
    for raw in reversed(lines):
        m = XCTEST_ERROR_DETAIL.search(raw)
        if m:
            return truncate_summary(m.group(1))
    for raw in reversed(lines):
        if "error:" in raw:
            idx = raw.find("error:")
            return truncate_summary(raw[idx + len("error:") :])
    return "-"


def extract_crash_summary(lines: List[str]) -> str:
    fatal: Optional[str] = None
    signal: Optional[str] = None
    for raw in lines:
        if fatal is None:
            m_fatal = FATAL_LINE.search(raw)
            if m_fatal:
                fatal = m_fatal.group(1).strip()
        m_sig = CRASH_SIGNAL.search(raw)
        if m_sig:
            signal = m_sig.group(1).strip()
    parts = [p for p in (fatal, signal) if p]
    if parts:
        return truncate_summary(" / ".join(parts))
    return "途中クラッシュ"


def parse_test_log(text: str) -> List[TestFailureEvent]:
    """テスト実行ログをテストバンドル単位の状態機械で解析し、失敗・ハング・クラッシュを抽出する。"""
    bundles: List[BundleState] = []
    bundle: Optional[BundleState] = None
    closing = False
    orphan_stalls: List[Tuple[str, str]] = []

    for raw_line in text.splitlines():
        line = strip_log_prefix(raw_line)

        m_stall = STALL_LINE.search(line)
        if m_stall:
            if m_stall.group(2) and m_stall.group(3) and m_stall.group(4):
                test_name = f"{m_stall.group(2)}.{m_stall.group(3)}.{m_stall.group(4)}"
            else:
                test_name = m_stall.group(5) or "(不明)"
            reason = m_stall.group(1).strip().rstrip("。").strip()
            entry = (test_name, truncate_summary(reason or "無出力または時間上限で打切り"))
            if bundle is not None:
                bundle.stalled.append(entry)
            else:
                orphan_stalls.append(entry)
            continue

        m_end = CASE_END.search(line)
        if m_end and bundle is not None:
            test_name = f"{m_end.group(1)}.{m_end.group(2)}.{m_end.group(3)}"
            if m_end.group(4) == "failed":
                bundle.failed_cases.append((test_name, extract_fail_summary(bundle.unfinished_lines)))
            bundle.unfinished = None
            bundle.unfinished_lines = []
            continue

        m_start = CASE_START.search(line)
        if m_start and bundle is not None:
            bundle.unfinished = f"{m_start.group(1)}.{m_start.group(2)}.{m_start.group(3)}"
            bundle.unfinished_lines = []
            continue

        if BUNDLE_START.search(line):
            bundle = BundleState()
            bundles.append(bundle)
            closing = False
            continue

        if BUNDLE_END.search(line) and bundle is not None:
            closing = True
            continue

        if closing and bundle is not None:
            m_exec = EXECUTED.search(line)
            if m_exec:
                bundle.executed = int(m_exec.group(1))
                closing = False
                continue

        if bundle is not None and bundle.unfinished is not None:
            bundle.unfinished_lines.append(line)

    events: List[TestFailureEvent] = []
    for b in bundles:
        for test_name, summary in b.failed_cases:
            events.append(TestFailureEvent(test=test_name, kind="fail", summary=summary))
        if b.stalled:
            for test_name, summary in b.stalled:
                events.append(TestFailureEvent(test=test_name, kind="stall", summary=summary))
        elif b.executed is None and b.unfinished is not None:
            events.append(
                TestFailureEvent(
                    test=b.unfinished,
                    kind="crash",
                    summary=extract_crash_summary(b.unfinished_lines),
                )
            )
    for test_name, summary in orphan_stalls:
        events.append(TestFailureEvent(test=test_name, kind="stall", summary=summary))
    return events


def run_gh(args: List[str]) -> str:
    try:
        proc = subprocess.run(
            ["gh"] + args,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            check=False,
        )
    except FileNotFoundError as exc:
        raise GitHubAPIError("gh コマンドが見つかりません。GitHub CLI を導入して認証してください。") from exc
    if proc.returncode == 0:
        return proc.stdout
    stderr = (proc.stderr or proc.stdout).strip()
    status_match = re.search(r"HTTP (\d{3})", stderr)
    status_code = int(status_match.group(1)) if status_match else None
    rate_limited = status_code == 429 or (
        status_code == 403 and ("rate limit" in stderr.lower() or "secondary rate" in stderr.lower())
    )
    if rate_limited:
        raise GitHubAPIError(
            f"GitHub API のレート制限に達しました（HTTP {status_code}）: {stderr}",
            status_code=status_code,
        )
    raise GitHubAPIError(
        f"gh {' '.join(args[:3])} が失敗しました: {stderr}",
        status_code=status_code,
    )


def gh_api_json(endpoint: str) -> Dict[str, Any]:
    raw = run_gh(["api", endpoint])
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise GitHubAPIError(f"API 応答の JSON 解析に失敗しました（{endpoint}）: {exc}") from exc
    if not isinstance(data, dict):
        raise GitHubAPIError(f"予期しない API 応答形式です（{endpoint}）")
    return data


def resolve_repo(explicit: Optional[str]) -> str:
    if explicit:
        return explicit
    out = run_gh(["repo", "view", "--json", "nameWithOwner", "-q", ".nameWithOwner"]).strip()
    if not out or "/" not in out:
        raise GitHubAPIError("対象リポジトリを特定できません。--repo OWNER/REPO を指定してください。")
    return out


def fetch_completed_runs(
    repo: str, workflow: str, limit: int, branch: Optional[str]
) -> List[Dict[str, Any]]:
    runs: List[Dict[str, Any]] = []
    seen_run_ids: Set[int] = set()
    page = 1
    per_page = min(100, limit)
    encoded_workflow = quote(workflow, safe="")
    branch_query = f"&branch={quote(branch, safe='')}" if branch else ""
    while len(runs) < limit:
        endpoint = (
            f"/repos/{repo}/actions/workflows/{encoded_workflow}/runs"
            f"?status=completed&per_page={per_page}&page={page}{branch_query}"
        )
        payload = gh_api_json(endpoint)
        batch = payload.get("workflow_runs") or []
        if not batch:
            break
        for run in batch:
            run_id = int(run["id"])
            if run_id in seen_run_ids:
                continue
            seen_run_ids.add(run_id)
            runs.append(run)
            if len(runs) >= limit:
                break
        if len(batch) < per_page:
            break
        page += 1
    return runs[:limit]


def classify_attempt(
    attempt_conclusion: str, jobs: List[Dict[str, Any]]
) -> Tuple[str, Optional[int]]:
    """試行単位の結論とジョブ・ステップ一覧から失敗区分とテスト失敗ジョブ ID を返す。"""
    build_job = next((j for j in jobs if j.get("name") == "build-test"), None)
    lint_job = next((j for j in jobs if j.get("name") == "lint-format"), None)

    build_steps = (build_job.get("steps") or []) if build_job else []
    build_step = next((s for s in build_steps if s.get("name") == "build (incl. tests)"), None)
    test_step = next((s for s in build_steps if s.get("name") == "test"), None)

    if attempt_conclusion == "cancelled":
        return ("cancelled", None)
    if test_step and test_step.get("conclusion") == "cancelled":
        return ("cancelled", None)
    if attempt_conclusion == "success":
        return ("success", None)
    if attempt_conclusion not in ("failure", "timed_out"):
        return ("other_non_failure", None)

    if build_job:
        build_job_conclusion = build_job.get("conclusion") or ""
        if len(build_steps) == 0 and build_job_conclusion in ("failure", "timed_out", "cancelled"):
            return ("runner_acquisition", None)
        if build_step and build_step.get("conclusion") in ("failure", "timed_out"):
            return ("build_failure", None)
        if build_step:
            build_num = int(build_step.get("number") or 0)
            pre_failed = any(
                int(s.get("number") or 0) < build_num
                and s.get("conclusion") in ("failure", "timed_out")
                for s in build_steps
            )
            if pre_failed:
                return ("setup_failure", None)
            if (
                build_step.get("conclusion") == "success"
                and test_step
                and test_step.get("conclusion") in ("failure", "timed_out")
            ):
                job_id = build_job.get("id")
                return ("test_failure", int(job_id) if job_id is not None else None)
        elif any(s.get("conclusion") in ("failure", "timed_out") for s in build_steps):
            return ("setup_failure", None)

    if lint_job and lint_job.get("conclusion") in ("failure", "timed_out"):
        return ("lint_format", None)
    return ("other_failure", None)


def fetch_attempt_detail(
    repo: str, run: Dict[str, Any], attempt: int
) -> Tuple[int, int, str, str, List[Dict[str, Any]]]:
    run_id = int(run["id"])
    latest_attempt = int(run.get("run_attempt") or 1)
    if attempt < latest_attempt:
        attempt_data = gh_api_json(f"/repos/{repo}/actions/runs/{run_id}/attempts/{attempt}")
        conclusion = str(attempt_data.get("conclusion") or "")
        occurred_at = str(
            attempt_data.get("run_started_at")
            or attempt_data.get("updated_at")
            or attempt_data.get("created_at")
            or run.get("created_at")
            or ""
        )
    else:
        conclusion = str(run.get("conclusion") or "")
        occurred_at = str(
            run.get("run_started_at") or run.get("updated_at") or run.get("created_at") or ""
        )
    jobs_payload = gh_api_json(
        f"/repos/{repo}/actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100"
    )
    jobs = jobs_payload.get("jobs") or []
    return (run_id, attempt, conclusion, occurred_at, jobs)


def fetch_job_log(repo: str, job_id: int) -> Tuple[int, Optional[str]]:
    endpoint = f"/repos/{repo}/actions/jobs/{job_id}/logs"
    try:
        text = run_gh(["api", "--allow-escape-sequences", endpoint])
        return (job_id, text)
    except GitHubAPIError as exc:
        if "unknown flag: --allow-escape-sequences" in str(exc):
            try:
                text = run_gh(["api", endpoint])
                return (job_id, text)
            except GitHubAPIError as retry_exc:
                if retry_exc.status_code in (404, 410):
                    return (job_id, None)
                raise
        if exc.status_code in (404, 410):
            return (job_id, None)
        raise


def collect_target_attempts(runs: List[Dict[str, Any]]) -> List[Tuple[Dict[str, Any], int]]:
    targets: List[Tuple[Dict[str, Any], int]] = []
    for run in runs:
        conclusion = str(run.get("conclusion") or "")
        run_attempt = int(run.get("run_attempt") or 1)
        if conclusion in ("failure", "timed_out"):
            for attempt in range(1, run_attempt + 1):
                targets.append((run, attempt))
        elif conclusion in ("success", "cancelled") and run_attempt > 1:
            for attempt in range(1, run_attempt):
                targets.append((run, attempt))
    return targets


def format_timestamp(iso_str: str) -> str:
    if len(iso_str) >= 16 and "T" in iso_str:
        return iso_str[:16].replace("T", " ") + "Z"
    return iso_str or "-"


def build_report(
    repo: str,
    workflow: str,
    branch: Optional[str],
    runs: List[Dict[str, Any]],
    attempts: List[AttemptRecord],
) -> str:
    run_conclusions = Counter(str(r.get("conclusion") or "unknown") for r in runs)
    attempt_categories = Counter(a.category for a in attempts)
    test_failures = [a for a in attempts if a.category == "test_failure"]
    log_unavailable_count = sum(1 for a in test_failures if a.log_unavailable)

    unidentified_test_failures = 0

    aggregates: Dict[str, TestAggregate] = {}
    seen_attempts: Set[Tuple[str, int, int, str]] = set()
    for record in test_failures:
        if record.log_unavailable:
            continue
        if not record.events:
            unidentified_test_failures += 1
            continue
        seen_tests: Set[str] = set()
        for ev in record.events:
            dedupe_key = (ev.test, record.run_id, record.attempt, ev.kind)
            if dedupe_key in seen_attempts:
                continue
            seen_attempts.add(dedupe_key)

            agg = aggregates.get(ev.test)
            if agg is None:
                agg = TestAggregate(test=ev.test)
                aggregates[ev.test] = agg

            if ev.kind == "fail":
                agg.fail += 1
            elif ev.kind == "crash":
                agg.crash += 1
            elif ev.kind == "stall":
                agg.stall += 1

            if ev.test not in seen_tests:
                if record.rerun_passed:
                    agg.rerun_passed += 1
                if record.same_sha_passed:
                    agg.same_sha_passed += 1
                if record.branch:
                    agg.branches.add(record.branch)
                if record.branch == "main":
                    agg.main_count += 1
                seen_tests.add(ev.test)

            if record.occurred_at >= agg.latest_at:
                agg.latest_at = record.occurred_at
                agg.latest_summary = ev.summary

    fail_events = sum(a.fail for a in aggregates.values())
    crash_events = sum(a.crash for a in aggregates.values())
    stall_events = sum(a.stall for a in aggregates.values())

    flaky = [a for a in aggregates.values() if a.is_flaky_candidate]
    single_pr = [a for a in aggregates.values() if not a.is_flaky_candidate]

    flaky.sort(key=lambda a: (-a.total, -a.evidence_score, a.test))
    single_pr.sort(key=lambda a: (-a.total, a.test))

    out: List[str] = ["# CI flaky レポート", ""]
    out.append("## 1. 集計概要")
    out.append("")
    out.append(f"- リポジトリ: {format_code_cell(repo, in_table=False)}")
    out.append(f"- ワークフロー: {format_code_cell(workflow, in_table=False)}")
    if branch:
        out.append(f"- ブランチ絞り込み: {format_code_cell(branch, in_table=False)}")
    out.append(f"- 対象完了 run 数: **{len(runs)}**（再実行あり: {sum(1 for r in runs if int(r.get('run_attempt') or 1) > 1)}）")
    out.append(f"- 分析試行数: **{len(attempts)}**")
    out.append("")
    out.append("| 区分 | 件数 | 備考 |")
    out.append("|---|---:|---|")
    out.append(f"| run 成功 | {run_conclusions['success']} | 最終結果が `success` の run |")
    out.append(f"| run キャンセル | {run_conclusions['cancelled']} | 最終結果が `cancelled` の run |")
    out.append(f"| run 失敗／時間切れ | {run_conclusions['failure'] + run_conclusions['timed_out']} | 最終結果が `failure` または `timed_out` の run |")
    if attempt_categories["success"]:
        out.append(f"| 試行: 成功 | {attempt_categories['success']} | 再実行前に成功していた過去試行 |")
    if attempt_categories["other_non_failure"]:
        out.append(
            f"| 試行: その他非失敗 | {attempt_categories['other_non_failure']} | `skipped` / `neutral` 等の過去試行 |"
        )
    out.append(f"| 試行: キャンセル | {attempt_categories['cancelled']} | 試行または `test` ステップが `cancelled` |")
    out.append(f"| 試行: ランナー確保失敗 | {attempt_categories['runner_acquisition']} | `build-test` のステップ未実行（0 件）失敗 |")
    out.append(f"| 試行: lint-format 失敗 | {attempt_categories['lint_format']} | `lint-format` のみ失敗 |")
    out.append(f"| 試行: ビルド失敗 | {attempt_categories['build_failure']} | `build (incl. tests)` ステップ失敗 |")
    out.append(f"| 試行: セットアップ失敗 | {attempt_categories['setup_failure']} | ビルド前ステップ失敗 |")
    test_breakdown = (
        f"通常失敗 {fail_events} / クラッシュ {crash_events} / ハング {stall_events}"
        + (f" / 詳細未特定 {unidentified_test_failures}" if unidentified_test_failures else "")
    )
    out.append(f"| 試行: テスト失敗 | {attempt_categories['test_failure']} | {test_breakdown} |")
    out.append(f"| 試行: その他失敗 | {attempt_categories['other_failure']} | 上記以外の失敗 |")
    out.append(f"| ログ取得不可 | {log_unavailable_count} | 保持期限切れ等（HTTP 404/410） |")

    out += ["", "## 2. flaky 候補一覧（頻度順）", ""]
    if not flaky:
        out.append("該当する flaky 候補はありません。")
    else:
        out.append(
            "| 順位 | テスト | 回数 | 内訳 (fail/crash/stall) | 再実行通過 | 同一SHA通過 | ブランチ数 | main | 直近発生 | 要約 |"
        )
        out.append("|---:|---|---:|---|---:|---:|---:|---:|---|---|")
        for idx, agg in enumerate(flaky, 1):
            breakdown = f"{agg.fail}/{agg.crash}/{agg.stall}"
            out.append(
                f"| {idx} | {format_code_cell(agg.test)} | {agg.total} | {breakdown} | "
                f"{agg.rerun_passed} | {agg.same_sha_passed} | {len(agg.branches)} | "
                f"{agg.main_count} | {format_timestamp(agg.latest_at)} | "
                f"{escape_markdown_cell(agg.latest_summary)} |"
            )

    out += ["", "## 3. 単一 PR 失敗（参考）", ""]
    if not single_pr:
        out.append("該当する単一 PR 失敗はありません。")
    else:
        out.append(f"<details><summary>単一 PR 失敗（{len(single_pr)} 件）</summary>")
        out.append("")
        out.append("| テスト | 回数 | ブランチ | 直近発生 | 要約 |")
        out.append("|---|---:|---|---|---|")
        for agg in single_pr:
            branch_name = next(iter(agg.branches), "-")
            out.append(
                f"| {format_code_cell(agg.test)} | {agg.total} | {format_code_cell(branch_name)} | "
                f"{format_timestamp(agg.latest_at)} | {escape_markdown_cell(agg.latest_summary)} |"
            )
        out.append("")
        out.append("</details>")

    return "\n".join(out)


def parse_args(argv: List[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="GitHub Actions の直近 CI 実行から flaky テスト候補を集計して Markdown 出力します。"
    )
    parser.add_argument(
        "--limit",
        type=int,
        default=200,
        help="対象とする完了済み run 件数（既定: 200）",
    )
    parser.add_argument(
        "--workflow",
        default="ci.yml",
        help="対象ワークフローファイル名または ID（既定: ci.yml）",
    )
    parser.add_argument(
        "--repo",
        default=None,
        help="対象リポジトリ OWNER/REPO（省略時は gh repo view から解決）",
    )
    parser.add_argument(
        "--branch",
        default=None,
        help="対象ブランチ名（省略時は全ブランチ）",
    )
    parser.add_argument(
        "--workers",
        type=int,
        default=8,
        help="gh api 並列取得スレッド数（既定: 8）",
    )
    args = parser.parse_args(argv)
    if args.limit < 1:
        parser.error("--limit は 1 以上を指定してください")
    if args.workers < 1:
        parser.error("--workers は 1 以上を指定してください")
    return args


def _run_parallel(
    workers: int, fn: Callable[..., T], arg_tuples: Sequence[Tuple[Any, ...]]
) -> List[T]:
    if not arg_tuples:
        return []
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futures = [pool.submit(fn, *args) for args in arg_tuples]
        try:
            for fut in as_completed(futures):
                fut.result()
        except BaseException:
            for fut in futures:
                fut.cancel()
            raise
        # 完了順の揺れを排し、投入順で決定論的に回収する
        return [fut.result() for fut in futures]


def analyze(args: argparse.Namespace) -> str:
    repo = resolve_repo(args.repo)
    runs = fetch_completed_runs(repo, args.workflow, args.limit, args.branch)

    sha_success_runs: Dict[str, Set[int]] = defaultdict(set)
    for run in runs:
        if run.get("conclusion") == "success" and run.get("head_sha"):
            sha_success_runs[str(run["head_sha"])].add(int(run["id"]))

    targets = collect_target_attempts(runs)
    run_by_id = {int(r["id"]): r for r in runs}

    details = _run_parallel(
        args.workers,
        fetch_attempt_detail,
        [(repo, run, attempt) for run, attempt in targets],
    )

    # 同一 run の後続試行で成功したかを判定するため、全試行の結論マップを組む
    attempt_conclusions: Dict[Tuple[int, int], str] = {}
    for run in runs:
        run_id = int(run["id"])
        latest = int(run.get("run_attempt") or 1)
        attempt_conclusions[(run_id, latest)] = str(run.get("conclusion") or "")
    for run_id, attempt, conclusion, _, _ in details:
        attempt_conclusions[(run_id, attempt)] = conclusion

    attempts: List[AttemptRecord] = []
    for run_id, attempt, conclusion, occurred_at, jobs in details:
        run = run_by_id[run_id]
        latest = int(run.get("run_attempt") or 1)
        head_sha = str(run.get("head_sha") or "")
        branch = str(run.get("head_branch") or "")
        category, test_job_id = classify_attempt(conclusion, jobs)
        rerun_passed = any(
            attempt_conclusions.get((run_id, later)) == "success"
            for later in range(attempt + 1, latest + 1)
        )
        same_sha_passed = bool(sha_success_runs.get(head_sha, set()) - {run_id})
        attempts.append(
            AttemptRecord(
                run_id=run_id,
                attempt=attempt,
                branch=branch,
                occurred_at=occurred_at,
                category=category,
                test_job_id=test_job_id,
                rerun_passed=rerun_passed,
                same_sha_passed=same_sha_passed,
            )
        )

    test_job_records = [a for a in attempts if a.category == "test_failure" and a.test_job_id is not None]
    unique_job_ids = sorted({a.test_job_id for a in test_job_records if a.test_job_id is not None})
    logs_by_job: Dict[int, Optional[str]] = dict(
        _run_parallel(
            args.workers,
            fetch_job_log,
            [(repo, job_id) for job_id in unique_job_ids],
        )
    )

    for record in attempts:
        if record.category != "test_failure":
            continue
        if record.test_job_id is None:
            record.log_unavailable = True
            continue
        log_text = logs_by_job.get(record.test_job_id)
        if log_text is None:
            record.log_unavailable = True
        else:
            record.events = parse_test_log(log_text)

    return build_report(repo, args.workflow, args.branch, runs, attempts)


def main(argv: Optional[List[str]] = None) -> int:
    args = parse_args(sys.argv[1:] if argv is None else argv)
    try:
        report = analyze(args)
    except GitHubAPIError as exc:
        print(f"エラー: {exc}", file=sys.stderr)
        return 1
    print(report)
    return 0


if __name__ == "__main__":
    sys.exit(main())
