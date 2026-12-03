import XCTest

@testable import Orbe

/// パレットから始める agent への最初の入力（`WorktreePaletteFirstInput`）。Issue・PR はその項目のページを指し、自然文は
/// 打ったまま渡し、shell には何も渡さない。起動コマンドへの置き方と引用は `AgentCatalog` が持つ（`AgentCatalogTests`）。
///
/// 壊れると何が起きるか: agent が読む先を取り違える（PR の作業で Issue のページを読む）。空の自然文が空の発言として
/// agent に送られる。shell のタブに、存在しないコマンドとして文が打ち込まれる。
final class WorktreePaletteFirstInputTests: OrbeTestCase {
  private let item = GitHubItemID(repo: "o/n", number: 221)!
  private let claude = WorktreePaletteTarget.agent(
    ResolvedAgent(command: "claude", source: .detected(path: "/bin/claude")))

  func testAnIssueAndAPullRequestPointToTheirOwnPages() throws {
    let l10n = LocalizationStore(language: .ja)
    let issue = try XCTUnwrap(
      WorktreePaletteFirstInput.text(for: .item(item, kind: .issue), target: claude, l10n: l10n))
    let pullRequest = try XCTUnwrap(
      WorktreePaletteFirstInput.text(for: .item(item, kind: .pr), target: claude, l10n: l10n))

    XCTAssertTrue(issue.contains("https://github.com/o/n/issues/221"), issue)
    XCTAssertTrue(pullRequest.contains("https://github.com/o/n/pull/221"), pullRequest)
  }

  func testNaturalTextIsPassedTrimmedAndBlankTextPassesNothing() {
    let l10n = LocalizationStore(language: .en)
    XCTAssertEqual(
      WorktreePaletteFirstInput.text(for: .text("  ログインを直す\n"), target: claude, l10n: l10n),
      "ログインを直す")
    XCTAssertNil(WorktreePaletteFirstInput.text(for: .text(" \n "), target: claude, l10n: l10n))
  }

  func testShellGetsNoFirstInput() {
    let l10n = LocalizationStore(language: .ja)
    for subject: WorktreePaletteFirstInput.Subject in [.item(item, kind: .issue), .text("直す")] {
      XCTAssertNil(WorktreePaletteFirstInput.text(for: subject, target: .shell, l10n: l10n))
    }
  }
}
