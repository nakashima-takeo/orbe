import OrbeTestSupport
import XCTest

@testable import Orbe

/// 同じ名前のタグを持つブランチが、worktree パレットに**ブランチの正確な名前**で出て、Enter がそのブランチの
/// worktree を作ること（`WorktreePaletteDataProvider`）。実 git の一時リポジトリで git 列挙 → 行 → Enter まで通して測る。
///
/// ここが破れると、Enter でブランチではなく detached な worktree ができる——エラーにならず、違うものの上で
/// エージェントが仕事を始める。
@MainActor
final class WorktreePaletteBranchNameTests: OrbeTestCase {
  func testEnterOnABranchSharingATagNameChecksOutTheBranchNotDetached() throws {
    let repo = try TempGitRepo()
    XCTAssertTrue(repo.git(["branch", "solo"]).isSuccess)
    XCTAssertTrue(repo.git(["tag", "solo"]).isSuccess)
    let palette = WorktreePaletteModel()
    let provider = WorktreePaletteDataProvider(
      cwd: repo.root, model: palette, localization: LocalizationStore(language: .ja),
      worktreeTemplate: "{parent}/wt-{slug}", openLists: .idle())
    provider.load()
    let solo = WorktreePaletteAction.open(.localBranch(name: "solo"))
    XCTAssertTrue(
      waitUntil(20) { palette.items.contains { $0.action == solo && $0.label == "solo" } },
      "未 checkout のローカルブランチの行にブランチ名で出る")

    var outcome: WorktreeRepoFacts.PrepareOutcome?
    provider.facts.prepareDirectory(for: .localBranch(name: "solo")) { outcome = $0 }
    XCTAssertTrue(waitUntil(30) { outcome != nil }, "解決が返らない")

    guard case .resolved(.ready(let path)) = outcome else {
      return XCTFail("worktree を作れない: \(String(describing: outcome))")
    }
    XCTAssertEqual(
      repo.git(["symbolic-ref", "-q", "HEAD"], in: path).stdoutText,
      "refs/heads/solo\n")
  }
}
