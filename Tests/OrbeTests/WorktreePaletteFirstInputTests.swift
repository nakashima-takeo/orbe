import XCTest

@testable import Orbe

/// パレットから Issue・PR で始める agent への最初の入力（`WorktreePaletteFirstInput`）。その項目のページを指す。
/// 起動コマンドへの置き方と引用は `AgentCatalog` が持つ（`AgentCatalogTests`）。
///
/// 壊れると何が起きるか: agent が読む先を取り違える（PR の作業で Issue のページを読む）。
final class WorktreePaletteFirstInputTests: OrbeTestCase {
  private let item = GitHubItemID(repo: "o/n", number: 221)!

  func testAnIssueAndAPullRequestPointToTheirOwnPages() {
    let l10n = LocalizationStore(language: .ja)
    let issue = WorktreePaletteFirstInput.text(
      for: .init(item: item, kind: .issue), l10n: l10n)
    let pullRequest = WorktreePaletteFirstInput.text(
      for: .init(item: item, kind: .pr), l10n: l10n)

    XCTAssertTrue(issue.contains("https://github.com/o/n/issues/221"), issue)
    XCTAssertTrue(pullRequest.contains("https://github.com/o/n/pull/221"), pullRequest)
  }
}
