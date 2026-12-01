import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR のレビューとチェックの結果の読み取り（`GitHubCLI.pullRequestResults`）。PATH に偽の `gh` を置いて本物の子プロセスで測る。
///
/// 壊れると何が起きるか: チェックの無い PR・判定の無い PR で読み取り全体が失敗し、概要の「状態」の 2 行が「取得できません」に
/// なる。コミットの状態（StatusContext）の失敗が数に入らず、失敗が在るのに赤い点が出ない。実行中のチェックが成功や失敗に
/// 数えられる。消えたアカウントの人の札が出る。100 件を越えるチェックの数が、読んだ一覧の数で止まる。GitHub が判定を返さない
/// リポジトリで、修正依頼の札が並んでいても値が判定を示さない。GitHub の判定（承認の数が足りないレビュー待ちなど）が札から
/// 導いた判定で上書きされる。スキップしたチェックに「0 秒」が出る。
final class GitHubCLIResultsTests: OrbeTestCase {
  private var dir: URL!
  private let id = GitHubItemID(repo: "o/2048", number: 7)!

  /// 偽 `gh`。どの問い合わせにも `answer` の中身を返す。
  override func setUpWithError() throws {
    dir = TestScratch.caseDir.appendingPathComponent("orbe-gh-results-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let script = """
      #!/bin/sh
      cat "\(dir.path)/answer"
      """
    let gh = dir.appendingPathComponent("gh").path
    try script.write(toFile: gh, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh)
    let path = dir.path
    ShellPATH.shared = ShellPATH(probe: { "\(path):/usr/bin:/bin" })
  }

  private func read(_ pullRequest: String) throws -> GitHubPullRequestResults {
    try #"{"data":{"repository":{"pullRequest":\#(pullRequest)}}}"#
      .write(to: dir.appendingPathComponent("answer"), atomically: true, encoding: .utf8)
    var result: Result<GitHubPullRequestResults, GitHubFailure>?
    let done = expectation(description: "pullRequestResults")
    GitHubCLI().pullRequestResults(id) {
      result = $0
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
    return try XCTUnwrap(result).get()
  }

  private func checkRun(
    _ name: String, status: String = "COMPLETED", conclusion: String?,
    started: String? = nil, completed: String? = nil, workflow: String? = "CI"
  ) -> String {
    let run = workflow.map { #"{"workflow":{"name":"\#($0)"}}"# } ?? "null"
    let json = { (value: String?) in value.map { "\"\($0)\"" } ?? "null" }
    return #"{"__typename":"CheckRun","name":"\#(name)","status":"\#(status)","#
      + #""conclusion":\#(json(conclusion)),"#
      + #""detailsUrl":"https://github.com/o/2048/runs/\#(name)","#
      + #""startedAt":\#(json(started)),"completedAt":\#(json(completed)),"#
      + #""checkSuite":{"workflowRun":\#(run)}}"#
  }

  /// 数は GitHub が数えた値で、チェックとコミットの状態を足す。一覧は、終わっていないチェックを実行中、終わったものを結論で分け、
  /// 所要時間は終わったチェックの始まりと終わりの時刻の差。人の一覧は、承認か修正依頼をした、アカウントの在る人だけ。
  func testReviewsAndChecksAreReadWithGitHubsCounts() throws {
    let reviews =
      #"{"totalCount":5,"nodes":[{"state":"CHANGES_REQUESTED","author":{"login":"sora"}},"#
      + #"{"state":"APPROVED","author":{"login":"ren"}},{"state":"APPROVED","author":null}]}"#
    let nodes = [
      checkRun(
        "build-test", conclusion: "FAILURE", started: "2026-11-30T10:00:00Z",
        completed: "2026-11-30T10:11:38Z"),
      checkRun("lint", status: "IN_PROGRESS", conclusion: nil, started: "2026-11-30T10:00:00Z"),
      checkRun("docs", conclusion: "SKIPPED", workflow: nil),
      #"{"__typename":"StatusContext","context":"ci/legacy","state":"ERROR","#
        + #""targetUrl":"https://ci.example.com/1"}"#,
    ]
    let rollup =
      #"{"contexts":{"totalCount":106,"#
      + #""checkRunCountsByState":[{"state":"FAILURE","count":1},{"state":"IN_PROGRESS","count":1},"#
      + #"{"state":"SKIPPED","count":1},{"state":"SUCCESS","count":101}],"#
      + #""statusContextCountsByState":[{"state":"ERROR","count":1},{"state":"SUCCESS","count":1}],"#
      + #""nodes":[\#(nodes.joined(separator: ","))]}}"#

    let results = try read(
      #"{"headRefOid":"h1","reviewDecision":"CHANGES_REQUESTED","#
        + #""latestOpinionatedReviews":\#(reviews),"statusCheckRollup":\#(rollup)}"#)

    XCTAssertEqual(results.headCommit, "h1")
    XCTAssertEqual(results.decision, .changesRequested)
    XCTAssertEqual(
      results.opinions,
      [
        .init(author: "sora", verdict: .changesRequested), .init(author: "ren", verdict: .approved),
      ],
      "消えたアカウントの人は出さない")
    XCTAssertEqual(results.unreadOpinions, 2)
    XCTAssertEqual(
      GitHubPullRequestResults.CheckState.allCases.map { results.checkCounts[$0] }, [2, 1, 102, 1],
      "失敗・実行中・成功・スキップの数は、チェックとコミットの状態の和で、読んだ一覧の数に依らない")
    XCTAssertEqual(
      results.checks,
      [
        .init(
          name: "build-test", workflow: "CI", state: .failed,
          url: "https://github.com/o/2048/runs/build-test", duration: 698),
        .init(
          name: "lint", workflow: "CI", state: .running,
          url: "https://github.com/o/2048/runs/lint", duration: nil),
        .init(
          name: "docs", workflow: nil, state: .skipped,
          url: "https://github.com/o/2048/runs/docs", duration: nil),
        .init(
          name: "ci/legacy", workflow: nil, state: .failed, url: "https://ci.example.com/1",
          duration: nil),
      ])
    XCTAssertEqual(results.unreadChecks, 102)
  }

  /// GitHub が判定を返さないときは、人ごとの最新のレビューから導く——修正依頼が 1 つでも在れば修正依頼、無くて承認が在れば
  /// 承認済み。GitHub が判定を返すときは、札と食い違ってもそれを使う。
  func testTheDecisionFollowsTheReviewsOnlyWhenGitHubGivesNone() throws {
    let reviews = { (states: [String]) in
      let nodes = states.enumerated().map { #"{"state":"\#($1)","author":{"login":"u\#($0)"}}"# }
      return #"{"totalCount":\#(states.count),"nodes":[\#(nodes.joined(separator: ","))]}"#
    }
    let decision = { (decision: String, states: [String]) in
      try self.read(
        #"{"headRefOid":"h1","reviewDecision":\#(decision),"#
          + #""latestOpinionatedReviews":\#(reviews(states)),"statusCheckRollup":null}"#
      ).decision
    }

    XCTAssertEqual(try decision("null", ["APPROVED", "CHANGES_REQUESTED"]), .changesRequested)
    XCTAssertEqual(try decision("null", ["APPROVED"]), .approved)
    XCTAssertEqual(try decision(#""REVIEW_REQUIRED""#, ["APPROVED"]), .reviewRequired)
  }

  /// 所要時間は、結論がスキップのチェックには持たせず、中立で終わったチェックには持たせる（どちらもスキップの側に数える）。
  func testASkippedCheckHasNoDurationButANeutralOneDoes() throws {
    let nodes = [
      checkRun(
        "docs", conclusion: "SKIPPED", started: "2026-11-30T10:00:00Z",
        completed: "2026-11-30T10:00:00Z"),
      checkRun(
        "labels", conclusion: "NEUTRAL", started: "2026-11-30T10:00:00Z",
        completed: "2026-11-30T10:00:34Z"),
    ]
    let results = try read(
      #"{"headRefOid":"h1","reviewDecision":null,"#
        + #""latestOpinionatedReviews":{"totalCount":0,"nodes":[]},"#
        + #""statusCheckRollup":{"contexts":{"totalCount":2,"#
        + #""checkRunCountsByState":[{"state":"SKIPPED","count":1},{"state":"NEUTRAL","count":1}],"#
        + #""statusContextCountsByState":[],"nodes":[\#(nodes.joined(separator: ","))]}}}"#)

    XCTAssertEqual(results.checks.map(\.state), [.skipped, .skipped], "前提: どちらもスキップの側")
    XCTAssertEqual(results.checks.map(\.duration), [nil, 34])
  }

  /// チェックが 1 つも無い PR（`statusCheckRollup` が null）・判定もレビューも無い PR は、読めて、数も一覧も空になる。
  func testAPullRequestWithoutChecksOrReviewsIsReadAsEmpty() throws {
    let results = try read(
      #"{"headRefOid":"h1","reviewDecision":null,"#
        + #""latestOpinionatedReviews":{"totalCount":0,"nodes":[]},"statusCheckRollup":null}"#)

    XCTAssertNil(results.decision)
    XCTAssertEqual(results.opinions, [])
    XCTAssertEqual(results.checkCounts.total, 0)
    XCTAssertEqual(results.checks, [])
    XCTAssertEqual(results.unreadChecks, 0)
  }
}
