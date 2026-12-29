import OrbeTestSupport
import XCTest

@testable import Orbe

extension WorktreeCleanFreshnessTests {

  func testStatusOfEveryWorktreeReachesTheListBeforePrune() throws {
    let releaseFetch = try makeSlowRemote()
    defer { releaseFetch() }
    try makeWorktree("wt-free", branch: "feat/free")
    try makeWorktree("wt-busy", branch: "feat/busy")
    let model = WorktreePaletteModel()
    let busy = WorktreeTabSnapshot(
      cwd: dir.appendingPathComponent("wt-busy").path, title: "", agentState: nil, isActive: true)
    let provider = makeProvider(model, usage: { WorktreeUsage(tabs: [busy]) })

    provider.load()

    XCTAssertTrue(
      waitUntil(20) {
        let list = provider.branchList()
        return list.main?.status != nil && list.items.count == 2
          && list.items.allSatisfy { $0.status != nil }
      }, "本体と両方の worktree の件数が届く")
    XCTAssertEqual(
      provider.branchList().items.map(\.tier), [.unoccupied, .occupied],
      "前提: タブの居ない worktree と居る worktree")
    XCTAssertNil(model.classification, "前提: まだ prune が着地していない")
  }

  func testStatusIsMeasuredOnceAndSharedByListAndClean() throws {
    let releaseFetch = try makeSlowRemote()
    try makeWorktree("wt-x", branch: "feat/x")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(
      waitUntil(20) { provider.branchList().items.first?.status != nil },
      "前提: 一覧に件数が届く")

    try "x".write(
      to: dir.appendingPathComponent("wt-x/new.txt"), atomically: true, encoding: .utf8)
    releaseFetch()
    XCTAssertTrue(waitUntil(30) { model.classification != nil && !provider.classificationPending })

    let listed = try XCTUnwrap(provider.branchList().items.first?.status)
    XCTAssertTrue(listed.isClean, "fetch の後に測り直さない")
    let cleaned = try XCTUnwrap(row(model, branch: "feat/x"))
    XCTAssertFalse(cleaned.vocabulary.contains(.untracked(1)), "掃除の画面も同じ 1 回の件数を出す")
  }

  func testRemainingWorktreesAreRemeasuredAfterDeletion() throws {
    try makeWorktree("wt-keep", branch: "feat/keep")
    try makeWorktree("wt-drop", branch: "feat/drop")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(waitUntil(30) { model.classification != nil && !provider.classificationPending })
    let keep = try XCTUnwrap(row(model, branch: "feat/keep"))
    XCTAssertFalse(keep.vocabulary.contains(.untracked(1)), "前提: 開いた時点では汚れていない")
    let drop = try XCTUnwrap(row(model, branch: "feat/drop"))

    try "x".write(
      to: dir.appendingPathComponent("wt-keep/new.txt"), atomically: true, encoding: .utf8)
    let deleted = expectation(description: "delete")
    provider.deleteWorktrees(
      [
        CleanDeleteRequest(path: drop.id, branch: "feat/drop", head: drop.head, deleteBranch: false)
      ],
      token: CleanRunToken(), progress: { _ in }, completion: { deleted.fulfill() })
    wait(for: [deleted], timeout: 30)

    XCTAssertTrue(
      waitUntil(30) {
        row(model, branch: "feat/keep")?.vocabulary.contains(.untracked(1)) == true
      }, "削除の後に測り直した件数が掃除の行に載る")
  }

  func testRowAwaitingRemeasureIsPendingNotUnverified() throws {
    try makeWorktree("wt-x", branch: "feat/x")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(waitUntil(30) { model.classification != nil && !provider.classificationPending })
    XCTAssertTrue(try XCTUnwrap(row(model, branch: "feat/x")).isReady, "前提: 一巡した行は確定している")

    provider.discardWorktreeStatuses()
    provider.rebuild()

    XCTAssertFalse(try XCTUnwrap(row(model, branch: "feat/x")).isReady)
    XCTAssertTrue(
      provider.classificationPending,
      "捨てた直後に取得中と読める（対の testCleanDoesNotWaitForTheStatusOfTheMainOrAnOccupiedWorktree が、"
        + "同じ時点で待たないことを確かめるための前提）")
  }

  func testCleanDoesNotWaitForTheStatusOfTheMainOrAnOccupiedWorktree() throws {
    try makeWorktree("wt-busy", branch: "feat/busy")
    let model = WorktreePaletteModel()
    let busy = WorktreeTabSnapshot(
      cwd: dir.appendingPathComponent("wt-busy").path, title: "", agentState: nil, isActive: true)
    let provider = makeProvider(model, usage: { WorktreeUsage(tabs: [busy]) })
    provider.load()
    XCTAssertTrue(waitUntil(30) { model.classification != nil && !provider.classificationPending })

    provider.discardWorktreeStatuses()
    provider.rebuild()

    XCTAssertFalse(model.classificationPending)
  }
}
