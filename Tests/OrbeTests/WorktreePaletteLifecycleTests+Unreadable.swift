import OrbeTestSupport
import XCTest

@testable import Orbe

extension WorktreePaletteLifecycleTests {
  func testARepositoryThatCannotBeReadStartsNothingAndIsReadAgainOnReturn() throws {
    let repo = try TempGitRepo()
    let git = FixtureGit(directory: repo.dir)
    try git.makeUnreadable()
    let wc = try controller(root: repo.root)
    defer { wc.session.finalizeHarnessForTermination() }
    let palette = try open(wc)
    palette.submit()
    XCTAssertTrue(palette.hasPendingActivation, "前提: 調べている間の Enter を預かる")
    pumpMain(until: { palette.source != .loading }, "調べ終わらない")
    guard case .reason(let reason)? = palette.source.failure else {
      return XCTFail("失敗にならない: \(palette.source)")
    }
    XCTAssertTrue(reason.hasPrefix("fatal: invalid gitfile format: "), reason)
    XCTAssertTrue(palette.items.isEmpty, "開始先を出さない")
    XCTAssertFalse(palette.isLocked, "預かった Enter は何も始めない")
    XCTAssertTrue(wc.model.worktreePalette === palette)
    XCTAssertTrue(wc.current.tabs.isEmpty)

    palette.query = "feat/new"
    palette.onQueryChanged()
    pumpMain(
      until: { palette.branchNameAnswer?.isValid == false }, "前提: 調べられない間は、名前も確かめられない")
    try git.makeReadable()
    palette.submit()
    XCTAssertEqual(palette.source, .loading)
    pumpMain(
      until: { palette.items.contains { $0.action == .createBranch(name: "feat/new") } },
      "調べ直した後に、入力してある名前のブランチを作る行が出ない")
  }
}
