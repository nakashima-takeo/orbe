import OrbeTestSupport
import XCTest

@testable import Orbe

/// 作業ツリーの汚れ（未コミットの変更と未追跡のファイル）の取得。壊れると、Branches の一覧の件数が `fetch --prune`
/// を待って遅れて出るか、一覧と掃除の画面が別の時点の件数を出すか、削除の後も古い件数のまま行が安全群に残るか、
/// 削除の後に安全群の行の自動チェックが外れるか、掃除の画面が本体・タブの居る worktree の件数を待つ。
extension WorktreeCleanFreshnessTests {

  /// 本体・タブの居る worktree・タブの居ない worktree のどれの件数も、`fetch --prune` の着地を待たずに一覧へ届く。
  func testStatusOfEveryWorktreeReachesTheListBeforePrune() throws {
    let releaseFetch = try makeSlowRemote()
    defer { releaseFetch() }
    try makeWorktree("wt-free", branch: "feat/free")
    try makeWorktree("wt-busy", branch: "feat/busy")
    let model = WorktreePaletteModel()
    let provider = makeProvider(
      model,
      tabs: [
        WorktreeTabSnapshot(
          cwd: dir.appendingPathComponent("wt-busy").path, title: "", agentState: nil,
          isActive: true)
      ])

    provider.load()

    XCTAssertTrue(
      waitUntil(20) {
        let list = provider.branchList(pullRequests: [:])
        return list.main?.status != nil && list.items.count == 2
          && list.items.allSatisfy { $0.status != nil }
      }, "本体と両方の worktree の件数が届く")
    XCTAssertEqual(
      provider.branchList(pullRequests: [:]).items.map(\.tier), [.unoccupied, .occupied],
      "前提: タブの居ない worktree と居る worktree")
    XCTAssertNil(model.classification, "前提: まだ prune が着地していない")
  }

  /// 件数は開くたびに 1 回だけ測り、`fetch --prune` の後には測り直さない（fetch は作業ツリーを変えない）。一覧と
  /// 掃除の画面は、その同じ 1 回の件数を出す。
  func testStatusIsMeasuredOnceAndSharedByListAndClean() throws {
    let releaseFetch = try makeSlowRemote()
    try makeWorktree("wt-x", branch: "feat/x")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(
      waitUntil(20) { provider.branchList(pullRequests: [:]).items.first?.status != nil },
      "前提: 一覧に件数が届く")

    try "x".write(
      to: dir.appendingPathComponent("wt-x/new.txt"), atomically: true, encoding: .utf8)
    releaseFetch()
    XCTAssertTrue(waitUntil(30) { model.classification != nil && !provider.classificationPending })

    let listed = try XCTUnwrap(provider.branchList(pullRequests: [:]).items.first?.status)
    XCTAssertTrue(listed.isClean, "fetch の後に測り直さない")
    let cleaned = try XCTUnwrap(row(model, branch: "feat/x"))
    XCTAssertFalse(cleaned.vocabulary.contains(.untracked(1)), "掃除の画面も同じ 1 回の件数を出す")
  }

  /// 削除が終わると、残った worktree の件数も測り直す（削除の前に開いた時点の件数のまま残さない）。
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

  /// 削除の後に測り直す件数が届くまで、その行は「確かめられなかった」ではなく取得中（選べない）。確かめられ
  /// なかったと読むと行が確定し、安全群の行に一度だけ自動で付く削除のチェックがそこで失われる。
  func testRowAwaitingRemeasureIsPendingNotUnverified() throws {
    try makeWorktree("wt-x", branch: "feat/x")
    let model = WorktreePaletteModel()
    let provider = makeProvider(model)
    provider.load()
    XCTAssertTrue(waitUntil(30) { model.classification != nil && !provider.classificationPending })
    XCTAssertTrue(try XCTUnwrap(row(model, branch: "feat/x")).isReady, "前提: 一巡した行は確定している")

    // 削除の完了と同じ状態（汚れの台帳を捨てた直後に、git の列挙の着地で組み直す）。
    provider.discardWorktreeStatuses()
    provider.rebuild()

    XCTAssertFalse(try XCTUnwrap(row(model, branch: "feat/x")).isReady)
    XCTAssertTrue(
      provider.classificationPending,
      "捨てた直後に取得中と読める（対の testCleanDoesNotWaitForTheStatusOfTheMainOrAnOccupiedWorktree が、"
        + "同じ時点で待たないことを確かめるための前提）")
  }

  /// 掃除の画面が汚れを読まない worktree（本体・タブの居る worktree）の件数は、届くのを待たない。待つと、巨大な本体の
  /// `git status` が遅いぶん、掃除の画面の待機が延びる。
  func testCleanDoesNotWaitForTheStatusOfTheMainOrAnOccupiedWorktree() throws {
    try makeWorktree("wt-busy", branch: "feat/busy")
    let model = WorktreePaletteModel()
    let provider = makeProvider(
      model,
      tabs: [
        WorktreeTabSnapshot(
          cwd: dir.appendingPathComponent("wt-busy").path, title: "", agentState: nil,
          isActive: true)
      ])
    provider.load()
    XCTAssertTrue(waitUntil(30) { model.classification != nil && !provider.classificationPending })

    // 削除の完了と同じ状態（汚れの台帳を捨てた直後に、git の列挙の着地で組み直す）。
    provider.discardWorktreeStatuses()
    provider.rebuild()

    XCTAssertFalse(model.classificationPending)
  }
}
