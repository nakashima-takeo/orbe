import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitWorktreeQueueTests: OrbeTestCase {
  private final class Turns {
    private(set) var begun: [String] = []
    private(set) var leased: [String: Bool] = [:]
    private var leases: [String: GitWorktreeQueue.Lease] = [:]
    private var leaves: [String: () -> Void] = [:]

    func enter(
      _ name: String, _ repository: String = "/repo/.git", handle: GitRunner.Handle = .init(),
      holding lease: GitWorktreeQueue.Lease? = nil
    ) {
      let key = GitWorktreeQueue.Key(commonDir: repository)
      GitWorktreeQueue.enter(key, handle: handle, holding: lease) { acquiredLease, leave in
        self.begun.append(name)
        self.leased[name] = acquiredLease != nil
        self.leases[name] = acquiredLease
        self.leaves[name] = leave
      }
    }

    func read(
      _ name: String, _ repository: String = "/repo/.git", handle: GitRunner.Handle = .init(),
      holding lease: GitWorktreeQueue.Lease? = nil
    ) {
      let key = GitWorktreeQueue.Key(commonDir: repository)
      GitWorktreeQueue.read(key, handle: handle, holding: lease) { acquired, leave in
        self.begun.append(name)
        self.leased[name] = acquired
        self.leaves[name] = leave
      }
    }

    func lease(for name: String) -> GitWorktreeQueue.Lease? { leases[name] }

    func leave(_ name: String) { leaves.removeValue(forKey: name)?() }

    func callLeaveTwice(_ name: String) {
      guard let fn = leaves.removeValue(forKey: name) else { return }
      fn()
      fn()
    }
  }

  func testTurnsOfTheSameRepositoryComeOneAtATimeInOrder() {
    let turns = Turns()
    for name in ["a", "b", "c"] { turns.enter(name) }
    turns.enter("other", "/other/.git")
    XCTAssertEqual(turns.begun, ["a", "other"], "違うリポジトリは待たせない")
    turns.leave("a")
    XCTAssertEqual(turns.begun, ["a", "other", "b"])
    turns.leave("b")
    turns.leave("c")
    turns.leave("other")
    turns.enter("later")
    XCTAssertEqual(turns.begun, ["a", "other", "b", "c", "later"], "空いた列は待たせない")
    turns.leave("later")
  }

  func testACancelledTurnLeavesTheLineWithoutWaiting() {
    let turns = Turns()
    let handle = GitRunner.Handle()
    turns.enter("a")
    turns.enter("cancelled", handle: handle)
    turns.enter("b")
    handle.cancel()
    nextTurn()
    XCTAssertEqual(turns.begun, ["a", "cancelled"])
    XCTAssertEqual(turns.leased["cancelled"], false, "待機中キャンセルでは Lease を渡さない")
    turns.leave("cancelled")
    XCTAssertEqual(turns.begun, ["a", "cancelled"], "まだ a の番")
    turns.leave("a")
    XCTAssertEqual(turns.begun, ["a", "cancelled", "b"])
    turns.enter("already cancelled", handle: handle)
    XCTAssertEqual(turns.begun.last, "already cancelled")
    XCTAssertEqual(turns.leased["already cancelled"], false, "事前キャンセルでは Lease を渡さない")
    turns.leave("already cancelled")
    turns.leave("b")
  }

  func testCancellingTheCurrentTurnDoesNotStartTheNext() {
    let turns = Turns()
    let handle = GitRunner.Handle()
    turns.enter("a", handle: handle)
    turns.enter("b")
    handle.cancel()
    nextTurn()
    XCTAssertEqual(turns.begun, ["a"])
    turns.leave("a")
    XCTAssertEqual(turns.begun, ["a", "b"])
    turns.leave("b")
  }

  func testReadsShareAndRespectFIFOWithWritesAndCancellation() {
    let turns = Turns()
    turns.read("r1")
    turns.read("r2")
    XCTAssertEqual(turns.begun, ["r1", "r2"], "読取同士は並走する")
    XCTAssertEqual(turns.leased["r1"], true)
    XCTAssertEqual(turns.leased["r2"], true)

    let cancelledWrite = GitRunner.Handle()
    turns.enter("w1", handle: cancelledWrite)
    turns.read("r3")
    XCTAssertEqual(turns.begun, ["r1", "r2"], "書込が待っている間は後続の読取も待つ")

    cancelledWrite.cancel()
    nextTurn()
    XCTAssertEqual(turns.begun, ["r1", "r2", "w1", "r3"], "待機中の書込が止まると後続の読取が即始まる")
    XCTAssertEqual(turns.leased["w1"], false)
    XCTAssertEqual(turns.leased["r3"], true)

    turns.enter("w2")
    turns.read("r4")
    turns.read("r5")
    turns.enter("w3")
    turns.callLeaveTwice("r1")
    turns.leave("r2")
    XCTAssertEqual(turns.begun, ["r1", "r2", "w1", "r3"], "全読取の完了まで書込は待つ")
    turns.leave("r3")
    XCTAssertEqual(turns.begun, ["r1", "r2", "w1", "r3", "w2"])
    turns.leave("w2")
    XCTAssertEqual(
      turns.begun, ["r1", "r2", "w1", "r3", "w2", "r4", "r5"],
      "書込完了後は待機中の連続読取を一括再開し後続書込の手前で止まる")
    XCTAssertEqual(turns.leased["r4"], true)
    XCTAssertEqual(turns.leased["r5"], true)
    turns.leave("r4")
    XCTAssertEqual(turns.begun, ["r1", "r2", "w1", "r3", "w2", "r4", "r5"])
    turns.leave("r5")
    XCTAssertEqual(turns.begun, ["r1", "r2", "w1", "r3", "w2", "r4", "r5", "w3"])
    XCTAssertEqual(turns.leased["w3"], true)
    turns.leave("w3")
  }

  func testDrainSkipsCancelledPendingTurnsBeforeWithdrawRuns() {
    let turns = Turns()
    let cancelledWrite = GitRunner.Handle()
    let cancelledRead = GitRunner.Handle()
    turns.enter("a")
    turns.enter("cw", handle: cancelledWrite)
    turns.read("cr", handle: cancelledRead)
    turns.read("after")

    cancelledWrite.cancel()
    cancelledRead.cancel()
    turns.leave("a")

    XCTAssertEqual(turns.begun, ["a", "cw", "cr", "after"])
    XCTAssertEqual(turns.leased["cw"], false, "drain 時にキャンセル済み書込へ Lease を渡さない")
    XCTAssertEqual(turns.leased["cr"], false, "drain 時にキャンセル済み読取を許可しない")
    XCTAssertEqual(turns.leased["after"], true)
    nextTurn()
    XCTAssertEqual(turns.begun, ["a", "cw", "cr", "after"], "後続の withdraw で二重通知しない")
    turns.leave("after")
  }

  func testReadCancellationIsNotAcquiredAndOtherRepositoriesDoNotWait() {
    let turns = Turns()
    let preCancelled = GitRunner.Handle()
    preCancelled.cancel()
    turns.read("pre", handle: preCancelled)
    XCTAssertEqual(turns.begun, ["pre"])
    XCTAssertEqual(turns.leased["pre"], false, "事前キャンセル済みの読取を許可しない")

    turns.enter("w1")
    turns.read("other", "/other/.git")
    XCTAssertEqual(turns.begun, ["pre", "w1", "other"], "別リポジトリの読取は他リポジトリの書込を待たない")
    XCTAssertEqual(turns.leased["other"], true)

    let waitingRead = GitRunner.Handle()
    turns.read("r-cancelled", handle: waitingRead)
    turns.enter("w2")
    XCTAssertEqual(turns.begun, ["pre", "w1", "other"])

    waitingRead.cancel()
    nextTurn()
    XCTAssertEqual(turns.begun, ["pre", "w1", "other", "r-cancelled"], "待機中の読取キャンセルは即離脱する")
    XCTAssertEqual(turns.leased["r-cancelled"], false)
    turns.leave("r-cancelled")
    XCTAssertEqual(turns.begun, ["pre", "w1", "other", "r-cancelled"], "実行中の書込は維持される")

    turns.leave("w1")
    XCTAssertEqual(turns.begun, ["pre", "w1", "other", "r-cancelled", "w2"])
    XCTAssertEqual(turns.leased["w2"], true)
    turns.leave("w2")
    turns.leave("other")
  }

  func testHoldingLeaseReentersImmediatelyAndRespectsCancellation() throws {
    let turns = Turns()
    turns.enter("outer")
    let outerLease = try XCTUnwrap(turns.lease(for: "outer"))
    turns.enter("waiting")
    XCTAssertEqual(turns.begun, ["outer"], "前提: 後続待機者が並んでいる")

    turns.enter("reenter-write", holding: outerLease)
    XCTAssertEqual(turns.begun, ["outer", "reenter-write"], "後続待機者があっても Lease 再入は即時開始する")
    XCTAssertEqual(turns.leased["reenter-write"], true)
    turns.leave("reenter-write")
    XCTAssertEqual(turns.begun, ["outer", "reenter-write"], "内側 leave 後も外側排他ターンは維持される")

    turns.read("reenter-read", holding: outerLease)
    XCTAssertEqual(turns.begun, ["outer", "reenter-write", "reenter-read"])
    XCTAssertEqual(turns.leased["reenter-read"], true)
    turns.leave("reenter-read")
    XCTAssertEqual(turns.begun, ["outer", "reenter-write", "reenter-read"])

    let cancelled = GitRunner.Handle()
    cancelled.cancel()
    turns.enter("reenter-write-cancelled", handle: cancelled, holding: outerLease)
    turns.read("reenter-read-cancelled", handle: cancelled, holding: outerLease)
    XCTAssertEqual(turns.leased["reenter-write-cancelled"], false, "事前キャンセル済みでは Lease を渡さない")
    XCTAssertEqual(turns.leased["reenter-read-cancelled"], false, "事前キャンセル済みでは読取を許可しない")
    turns.leave("reenter-write-cancelled")
    turns.leave("reenter-read-cancelled")
    XCTAssertFalse(turns.begun.contains("waiting"), "キャンセル再入後も外側排他ターンを解放しない")

    turns.leave("outer")
    XCTAssertEqual(turns.begun.last, "waiting", "外側 leave 後に後続待機者が開始する")
    turns.leave("waiting")
  }
}
