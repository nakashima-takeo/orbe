import XCTest

@testable import Orbe

/// open 一覧の 1 項目（`GitHubOpenItem`）を GraphQL の `issues` / `pullRequests` のノードから読む規則。
///
/// 壊れると何が起きるか: PR が Issue の区分に出る。チーム宛のレビュー依頼が個人宛と読まれ、「レビュー依頼 ·
/// あなた宛」と誤って出る、または「自分をレビュアーにする」の判定が狂う。消えたアカウントの作成者が 1 件
/// 混じっただけで、そのページの項目がまるごと出なくなる。
final class GitHubOpenItemTests: OrbeTestCase {
  private func decode(_ json: String) throws -> GitHubOpenItem {
    try JSONDecoder().decode(GitHubOpenItem.self, from: Data(json.utf8))
  }

  func testPullRequestNodeSplitsPersonalAndTeamReviewRequests() throws {
    let item = try decode(
      #"""
      {"__typename":"PullRequest","number":214,"title":"t","updatedAt":"2026-10-04T12:00:00Z",
       "author":{"login":"alice"},"assignees":{"nodes":[{"login":"bob"}]},
       "isDraft":true,"reviewDecision":"CHANGES_REQUESTED","body":"## 概要",
       "headRefName":"fix/x","baseRefName":"main","headRepository":{"name":"r"},
       "headRepositoryOwner":{"login":"alice"},"additions":12,"deletions":3,
       "commits":{"nodes":[{"commit":{"statusCheckRollup":{"state":"FAILURE"}}}]},
       "reviewRequests":{"nodes":[
         {"requestedReviewer":{"__typename":"User","login":"me"}},
         {"requestedReviewer":{"__typename":"Team","slug":"core","organization":{"login":"orbe"}}},
         {"requestedReviewer":{"__typename":"Bot"}},
         {"requestedReviewer":null}]}}
      """#)

    XCTAssertEqual(item.kind, .pr)
    XCTAssertEqual(item.updatedAt, ISO8601DateFormatter().date(from: "2026-10-04T12:00:00Z"))
    XCTAssertEqual(item.author, "alice")
    XCTAssertEqual(item.assignees, ["bob"])
    XCTAssertEqual(item.body, "## 概要")
    XCTAssertEqual(
      item.pullRequest,
      .init(
        isDraft: true, review: .changesRequested, checks: .failure, reviewers: ["me"],
        teams: ["orbe/core"], headRefName: "fix/x",
        headRepository: GitHubRepoName(nameWithOwner: "alice/r"), baseRefName: "main",
        additions: 12, deletions: 3))
    XCTAssertEqual(
      item.pullRequest?.head,
      GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "alice/r"), branch: "fix/x"))
  }

  /// head のリポジトリが消えた PR も一覧に入る。head のブランチ名は残り、照合に使う head は無い。
  func testPullRequestWhoseHeadRepositoryIsGoneKeepsItsBranchName() throws {
    let item = try decode(
      #"""
      {"__typename":"PullRequest","number":7,"title":"t","updatedAt":"2026-10-04T12:00:00Z",
       "author":null,"body":"","headRefName":"patch-1","baseRefName":"main",
       "headRepository":null,"headRepositoryOwner":null,"additions":0,"deletions":0}
      """#)

    XCTAssertEqual(item.pullRequest?.headRefName, "patch-1")
    XCTAssertEqual(item.pullRequest?.baseRefName, "main")
    XCTAssertNil(item.pullRequest?.headRepository)
    XCTAssertNil(item.pullRequest?.head)
    XCTAssertEqual(
      WorktreeBranchSubject(item, in: GitHubRepoName(nameWithOwner: "o/r")),
      .pullRequest(number: 7, head: nil), "作業を始める対象としては「head のリポジトリが消えている」")
  }

  /// Issue は PR の値を持たない。作成者が消えたアカウント（null）でも読める。
  func testIssueNodeHasNoPullRequestValuesAndToleratesAGhostAuthor() throws {
    let item = try decode(
      #"""
      {"__typename":"Issue","number":221,"title":"t","updatedAt":"2026-10-04T12:00:00Z",
       "author":null,"assignees":{"nodes":[]}}
      """#)

    XCTAssertEqual(item.kind, .issue)
    XCTAssertNil(item.pullRequest)
    XCTAssertNil(item.author)
    XCTAssertEqual(item.assignees, [])
    XCTAssertEqual(item.body, "", "本文が無ければ空")
  }

  func testIssueNodeReadsItsBodyAndLabels() throws {
    let item = try decode(
      #"""
      {"__typename":"Issue","number":221,"title":"t","updatedAt":"2026-10-04T12:00:00Z",
       "author":{"login":"alice"},"body":"手順:\n1. 開く","assignees":{"nodes":[]},
       "labels":{"nodes":[{"name":"bug"},{"name":"good first issue"},null]}}
      """#)

    XCTAssertEqual(item.body, "手順:\n1. 開く")
    XCTAssertEqual(item.labels, ["bug", "good first issue"])
    XCTAssertEqual(
      WorktreeBranchSubject(item, in: GitHubRepoName(nameWithOwner: "o/r")),
      .issue(GitHubItemID(repo: "o/r", number: 221)!), "作業を始める対象は一覧を取ったリポジトリの Issue")
  }

  /// 読む値はすべて問い合わせが頼んでいる（頼み忘れた値は、GitHub が返さずに黙って空になる）。
  func testPageQueriesAskForEveryValueTheItemReads() throws {
    let repo = GitHubRepoName(nameWithOwner: "o/r")
    let query = { (args: [String]) in args.first { $0.hasPrefix("query=") } ?? "" }
    let issues = query(GitHubCLI.openIssuesPageArguments(repo: repo, first: 1, after: nil))
    let pulls = query(GitHubCLI.openPullRequestsPageArguments(repo: repo, first: 1, after: nil))

    for field in ["body", "labels(first:10){nodes{name}}"] {
      XCTAssertTrue(issues.contains(field), "Issue: \(field)")
    }
    for field in [
      "body", "headRefName", "baseRefName", "headRepository{name}", "headRepositoryOwner{login}",
      "additions", "deletions",
    ] {
      XCTAssertTrue(pulls.contains(field), "PR: \(field)")
    }
  }

  /// 並べ直しの鍵（更新日時）が読めない項目は壊れた応答として扱う。
  func testUnreadableUpdatedAtIsRejected() {
    XCTAssertThrowsError(
      try decode(#"{"__typename":"Issue","number":1,"title":"t","updatedAt":"yesterday"}"#))
  }
}
