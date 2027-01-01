import XCTest

@testable import Orbe

final class WorktreeFirstInputTests: OrbeTestCase {
  private let item = GitHubItemID(repo: "o/n", number: 221)!

  func testAnIssueAndAPullRequestPointToTheirOwnPages() {
    let l10n = LocalizationStore(language: .ja)
    let issue = WorktreeFirstInput.text(
      for: .init(item: item, kind: .issue), l10n: l10n)
    let pullRequest = WorktreeFirstInput.text(
      for: .init(item: item, kind: .pr), l10n: l10n)

    XCTAssertTrue(issue.contains("https://github.com/o/n/issues/221"), issue)
    XCTAssertTrue(pullRequest.contains("https://github.com/o/n/pull/221"), pullRequest)
  }
}
