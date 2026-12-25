import XCTest

@testable import Orbe

final class EventHistoryTests: OrbeTestCase {
  private func stateEvent(_ tabId: Int, _ state: String) -> ControlEvent {
    .agentState(tabId: tabId, state: state, message: nil, sessionId: nil)
  }

  private func matchedSeq(_ replay: EventHistory.Replay) -> Int? {
    if case .match(let record) = replay { return record.seq }
    return nil
  }

  func testSeqIsOneMonotonicCounterAcrossKindsAndTabs() {
    var history = EventHistory(capacity: 8)
    XCTAssertEqual(history.latestSeq, 0, "イベント未発生なら 0")

    let seqs = [
      history.append(stateEvent(1, "working")),
      history.append(.title(tabId: 2, title: "t")),
      history.append(.pwd(tabId: 3, path: "/p")),
      history.append(.tabClosed(tabId: 1)),
    ].map(\.seq)

    XCTAssertEqual(seqs, [1, 2, 3, 4], "kind と tab を跨いで 1 本の seq が 1 から振られる")
    XCTAssertEqual(history.latestSeq, 4, "latestSeq は最後に振った seq")
  }

  func testEmptyHistoryOnlyAcceptsAfterZero() {
    let history = EventHistory(capacity: 8)

    guard case .none = history.replay(after: 0, where: { _ in true }) else {
      return XCTFail("空の履歴で after 0 は .none（待機を張る）")
    }
    guard case .future = history.replay(after: 1, where: { _ in true }) else {
      return XCTFail("空の履歴で after 1 は .future（観測しえない seq）")
    }
  }

  func testAfterAtOrBeyondLatestSeq() {
    var history = EventHistory(capacity: 8)
    _ = history.append(stateEvent(1, "done"))
    _ = history.append(stateEvent(1, "idle"))

    guard case .none = history.replay(after: 2, where: { _ in true }) else {
      return XCTFail("after == latestSeq は .none（全件が after 以前）")
    }
    guard case .future = history.replay(after: 3, where: { _ in true }) else {
      return XCTFail("after > latestSeq は .future")
    }
  }

  func testReplayReturnsTheFirstMatchAfterTheCursorInSeqOrder() {
    var history = EventHistory(capacity: 8)
    _ = history.append(stateEvent(1, "done"))
    _ = history.append(stateEvent(1, "working"))
    _ = history.append(stateEvent(1, "done"))
    _ = history.append(stateEvent(1, "done"))

    let replay = history.replay(after: 1) { $0.value == "done" }

    XCTAssertEqual(matchedSeq(replay), 3, "after より後で最初に一致した record を返す")
  }

  func testNoMatchAfterTheCursorIsNone() {
    var history = EventHistory(capacity: 8)
    _ = history.append(stateEvent(1, "done"))
    _ = history.append(stateEvent(1, "working"))

    guard case .none = history.replay(after: 1, where: { $0.value == "done" }) else {
      return XCTFail("after 以前の一致は数えず .none")
    }
  }

  func testEvictionBoundaryIsExactlyWhereAfterPlusOneHasBeenDropped() {
    var history = EventHistory(capacity: 3)
    for _ in 1...5 { _ = history.append(stateEvent(1, "done")) }

    XCTAssertEqual(
      matchedSeq(history.replay(after: 2, where: { _ in true })), 3,
      "after + 1 が最古の record なら replay できる（境界の内側）")
    guard case .evicted = history.replay(after: 1, where: { _ in true }) else {
      return XCTFail("seq 2 は既に落ちているので after 1 は .evicted")
    }
    guard case .evicted = history.replay(after: 0, where: { _ in true }) else {
      return XCTFail("after 0 も保持範囲より古い")
    }
  }

  func testReplayWalksInSeqOrderAfterTheRingWrapsAround() {
    var history = EventHistory(capacity: 3)
    _ = history.append(stateEvent(1, "a"))
    _ = history.append(stateEvent(1, "b"))
    _ = history.append(stateEvent(1, "c"))
    _ = history.append(stateEvent(1, "b"))

    let replay = history.replay(after: 1) { $0.value == "b" }

    XCTAssertEqual(matchedSeq(replay), 2, "物理順なら seq 4 が先に見えるが、seq 昇順で seq 2 を返す")
  }

  func testFullRingWithoutOverflowRetainsEverything() {
    var history = EventHistory(capacity: 3)
    for _ in 1...3 { _ = history.append(stateEvent(1, "done")) }

    XCTAssertEqual(
      matchedSeq(history.replay(after: 0, where: { _ in true })), 1, "満杯でも seq 1 は保持されている")
  }
}
