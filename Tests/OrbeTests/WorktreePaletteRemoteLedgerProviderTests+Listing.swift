import OrbeTestSupport
import XCTest

@testable import Orbe

/// remote の一覧の読み取りが台帳へ届く経路。読めない一覧を「remote が無い」と読まないことを固定する。
extension WorktreePaletteRemoteLedgerProviderTests {

  /// remote の一覧が読めなければ、どの行も「確かめられない」（空の一覧として確定させない）。空で確定
  /// させると、どの行も「GitHub の行でない」になり、clean がレビュー中の PR を持つ worktree を
  /// 「確かめて 0 件」と読む。
  func testUnreadableRemoteListLeavesEveryRowUnverified() throws {
    addRemote("origin", "me/r")
    try answer("me/r", found: "me/r")
    _ = try addWorktree("wt-feat", branch: "feat")
    let (_, provider) = makeProvider()
    provider.load()
    XCTAssertTrue(waitUntil(20) { provider.facts.remoteLedger != .pending }, "前提: 読めた一覧で台帳が確定する")

    provider.facts.remoteListing = .unreadable

    XCTAssertTrue(originUnverified(provider))
    XCTAssertEqual(provider.branchPRStates["feat"], .failed, "安全群に入らない側に倒れる")
  }
}
