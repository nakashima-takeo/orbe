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

    try git.makeReadable()
    palette.submit()
    XCTAssertEqual(palette.source, .loading)
    pumpMain(until: { palette.source.repository != nil }, "調べ直した結果が一覧にならない")
  }
}
