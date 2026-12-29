import XCTest

@testable import Orbe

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

  func testUnreadableUpdatedAtIsRejected() {
    XCTAssertThrowsError(
      try decode(#"{"__typename":"Issue","number":1,"title":"t","updatedAt":"yesterday"}"#))
  }
}
