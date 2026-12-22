import XCTest

@testable import Orbe

/// open 一覧の 1 項目（`GitHubOpenItem`）を GraphQL の `issues` / `pullRequests` のノードから読む規則。
///
/// 壊れると何が起きるか: PR が Issue の区分に出る。PR の CI・レビューの判定・head のブランチが違う値で出る。
/// 作成者のアカウントが消えた項目が 1 件混じっただけで、そのページの項目がまるごと出なくなる。
final class GitHubOpenItemTests: OrbeTestCase {
  private func decode(_ json: String) throws -> GitHubOpenItem {
    try JSONDecoder().decode(GitHubOpenItem.self, from: Data(json.utf8))
  }

  func testPullRequestNodeReadsItsValues() throws {
    let item = try decode(
      #"""
      {"__typename":"PullRequest","number":214,"title":"t","updatedAt":"2026-10-04T12:00:00Z",
       "author":{"login":"alice"},"assignees":{"nodes":[{"login":"bob"}]},
       "isDraft":true,"reviewDecision":"CHANGES_REQUESTED","bodyText":"概要",
       "headRefName":"fix/x","baseRefName":"main","headRepository":{"name":"r"},
       "headRepositoryOwner":{"login":"alice"},"additions":12,"deletions":3,
       "commits":{"nodes":[{"commit":{"statusCheckRollup":{"state":"FAILURE"}}}]}}
      """#)

    XCTAssertEqual(item.kind, .pr)
    XCTAssertEqual(item.updatedAt, ISO8601DateFormatter().date(from: "2026-10-04T12:00:00Z"))
    XCTAssertEqual(item.author, "alice")
    XCTAssertEqual(item.assignees, ["bob"])
    XCTAssertEqual(item.bodyText, "概要")
    XCTAssertEqual(
      item.pullRequest,
      .init(
        isDraft: true, review: .changesRequested, checks: .failure, headRefName: "fix/x",
        headRepository: GitHubRepoName(nameWithOwner: "alice/r"), baseRefName: "main",
        additions: 12, deletions: 3))
    XCTAssertEqual(
      item.pullRequest?.head,
      GitHubBranchRef(repo: GitHubRepoName(nameWithOwner: "alice/r"), branch: "fix/x"))
  }

  /// CI の結果は、GitHub の集約の状態を成功・失敗・実行中に分類して読む。チェックの無い PR は結果を持たず、一覧に残る。
  func testPullRequestNodeReadsTheCheckRollup() throws {
    let checks = { (rollup: String) in
      try self.decode(
        #"""
        {"__typename":"PullRequest","number":1,"title":"t","updatedAt":"2026-10-04T12:00:00Z",
         "headRefName":"b","baseRefName":"main","additions":0,"deletions":0,
         "commits":{"nodes":[{"commit":{"statusCheckRollup":\#(rollup)}}]}}
        """#
      ).pullRequest?.checks
    }

    XCTAssertEqual(try checks(#"{"state":"SUCCESS"}"#), .success)
    XCTAssertEqual(try checks(#"{"state":"ERROR"}"#), .failure, "コミットステータスのエラー")
    XCTAssertEqual(try checks(#"{"state":"PENDING"}"#), .pending)
    XCTAssertEqual(try checks(#"{"state":"EXPECTED"}"#), .pending, "まだ報告の無い必須のチェック")
    XCTAssertNil(try checks("null"))
  }

  /// head のリポジトリが消えた PR も一覧に入る。head のブランチ名は残り、照合に使う head は無い。
  func testPullRequestWhoseHeadRepositoryIsGoneKeepsItsBranchName() throws {
    let item = try decode(
      #"""
      {"__typename":"PullRequest","number":7,"title":"t","updatedAt":"2026-10-04T12:00:00Z",
       "author":null,"bodyText":"","headRefName":"patch-1","baseRefName":"main",
       "headRepository":null,"headRepositoryOwner":null,"additions":0,"deletions":0}
      """#)

    XCTAssertEqual(item.pullRequest?.headRefName, "patch-1")
    XCTAssertEqual(item.pullRequest?.baseRefName, "main")
    XCTAssertNil(item.pullRequest?.headRepository)
    XCTAssertNil(item.pullRequest?.head)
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
    XCTAssertEqual(item.bodyText, "", "本文が無ければ空")
  }

  func testIssueNodeReadsItsBodyAndLabels() throws {
    let item = try decode(
      #"""
      {"__typename":"Issue","number":221,"title":"t","updatedAt":"2026-10-04T12:00:00Z",
       "author":{"login":"alice"},"bodyText":"手順:\n1. 開く","assignees":{"nodes":[]},
       "labels":{"nodes":[{"name":"bug"},{"name":"good first issue"},null]}}
      """#)

    XCTAssertEqual(item.bodyText, "手順:\n1. 開く")
    XCTAssertEqual(item.labels, ["bug", "good first issue"])
  }

  /// 並べ直しの鍵（更新日時）が読めない項目は壊れた応答として扱う。
  func testUnreadableUpdatedAtIsRejected() {
    XCTAssertThrowsError(
      try decode(#"{"__typename":"Issue","number":1,"title":"t","updatedAt":"yesterday"}"#))
  }
}
