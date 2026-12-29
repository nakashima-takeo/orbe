import XCTest

@testable import Orbe

@MainActor
extension WorktreeCleanModelTests {

  func testPendingRowsAreShownButNotSelectable() {
    let m = WorktreeCleanModel()
    m.apply(rows: rows(readyPaths: []))
    XCTAssertEqual(m.rows.count, 3, "行そのものは出る")
    XCTAssertTrue(m.selectableRows.isEmpty, "揃っていない行は巡回の対象外")
    XCTAssertTrue(m.checked.isEmpty, "確定していない安全行は自動チェックされない")
    m.toggle(at: "/wt/safe-a")
    XCTAssertTrue(m.checked.isEmpty, "未確定行のタップは no-op")
    XCTAssertFalse(m.canExecute)
  }

  func testAutoCheckFiresOnceWhenARowSettles() {
    let m = WorktreeCleanModel()
    m.apply(rows: rows(readyPaths: []))
    m.apply(rows: rows(readyPaths: ["/wt/safe-a"]))
    XCTAssertEqual(m.checked, ["/wt/safe-a"], "確定した安全行だけが灯る")
    m.apply(rows: rows(readyPaths: ["/wt/safe-a", "/wt/caution"]))
    XCTAssertEqual(m.checked, ["/wt/safe-a"], "確認群は確定しても灯らない")
  }

  func testLaterLandingsNeverReviveAnUncheckedRow() {
    let m = WorktreeCleanModel()
    m.apply(rows: rows(readyPaths: ["/wt/safe-a"]))
    m.toggle(at: "/wt/safe-a")
    XCTAssertTrue(m.checked.isEmpty)
    m.apply(rows: rows(readyPaths: ["/wt/safe-a", "/wt/caution"]))
    XCTAssertTrue(m.checked.isEmpty, "確定済みの行のチェックは以後動かない")
  }

  func testManualChoiceSurvivesReclassificationUntilTheRowDisappears() {
    let model = WorktreeCleanModel()
    let path = "/wt/safe-a"
    let safe = rows(readyPaths: [path], paths: [path])
    let caution = WorktreeCleanClassifier.classify([
      WorktreeCleanFacts(path: path, openPR: .open(7))
    ])
    let inUse = WorktreeCleanClassifier.classify([
      WorktreeCleanFacts(path: path, openPR: .none, occupancy: .job(path: path))
    ])

    model.apply(rows: caution)
    model.toggle(at: path)
    model.apply(rows: safe)
    model.apply(rows: caution)
    XCTAssertEqual(model.requests().map(\.path), [path])

    model.apply(rows: [])
    model.apply(rows: safe)
    XCTAssertEqual(model.checked, [path])
    model.apply(rows: inUse)
    XCTAssertTrue(model.checked.isEmpty)
    model.apply(rows: safe)
    XCTAssertTrue(model.checked.isEmpty)
  }

  func testCursorFollowsTheSameWorktreeAcrossLandings() {
    let m = WorktreeCleanModel()
    m.apply(rows: rows(readyPaths: ["/wt/caution"]))
    XCTAssertEqual(m.cursorRow?.id, "/wt/caution")
    m.apply(rows: rows(readyPaths: ["/wt/safe-a", "/wt/safe-b", "/wt/caution"]))
    XCTAssertEqual(m.cursorRow?.id, "/wt/caution", "前に並ぶ行が増えても指す先は変わらない")
  }

  func testVanishedRowsDropTheirSelectionAndCursor() {
    let m = WorktreeCleanModel()
    m.apply(rows: rows(readyPaths: ["/wt/safe-a", "/wt/safe-b", "/wt/caution"]))
    m.toggle(at: "/wt/caution")
    m.chooseBranch(.delete)
    XCTAssertEqual(m.cursorRow?.id, "/wt/caution")

    m.apply(rows: rows(readyPaths: ["/wt/safe-a"], paths: ["/wt/safe-a"]))

    XCTAssertEqual(m.rows.map(\.id), ["/wt/safe-a"])
    XCTAssertEqual(m.checked, ["/wt/safe-a"], "消えた行の選択は残らない")
    XCTAssertTrue(m.branchChoice.isEmpty, "消えた行のブランチの扱いも残らない")
    XCTAssertEqual(m.cursorRow?.id, "/wt/safe-a", "近傍へ落ちる")
  }

  func testCheckedRowLeavesTheExecutionSetWhileItIsNotReady() {
    let m = WorktreeCleanModel()
    m.apply(rows: rows(readyPaths: ["/wt/safe-a"]))
    XCTAssertEqual(m.requests().map(\.path), ["/wt/safe-a"])

    m.apply(rows: rows(readyPaths: []))
    XCTAssertEqual(m.selectedCount, 0, "揃っていない行は数えない")
    XCTAssertEqual(m.branchDeleteCount, 0)
    XCTAssertTrue(m.requests().isEmpty, "⌘⏎ も撃たない")
    XCTAssertFalse(m.canExecute)
    XCTAssertTrue(m.checked.contains("/wt/safe-a"), "チェックそのものは覚えている")

    m.apply(rows: rows(readyPaths: ["/wt/safe-a"]))
    XCTAssertEqual(m.requests().map(\.path), ["/wt/safe-a"], "揃い直せばそのまま戻る")
  }

  func testApplyIsIgnoredOnceTheRunHasBegun() {
    let m = makeModel()
    m.beginRun(m.requests())
    m.apply(rows: [])
    XCTAssertEqual(m.rows.count, 4, "削除中の画面は据え置き")
    XCTAssertEqual(m.run?.requests.count, 2)
  }

  private func rows(readyPaths: Set<String>, paths: [String]? = nil) -> [CleanRow] {
    let all = ["/wt/safe-a", "/wt/safe-b", "/wt/caution"]
    return WorktreeCleanClassifier.classify(
      (paths ?? all).map { path in
        WorktreeCleanFacts(
          path: path, branch: "feat/\((path as NSString).lastPathComponent)", head: "aaa",
          track: .gone, openPR: readyPaths.contains(path) ? CleanOpenPR.none : .pending,
          status: GitWorktreeStatusCounts(modified: 0, untracked: 0),
          containment: path.hasSuffix("caution")
            ? .unmerged(count: 6) : .patchEquivalent(target: "main"),
          operation: .none, submoduleCommits: 0, unreferencedCommits: 0)
      })
  }
}
