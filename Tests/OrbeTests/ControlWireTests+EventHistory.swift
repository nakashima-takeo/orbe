import Foundation
import XCTest

@testable import Orbe

extension ControlWireTests {
  private func seq(_ response: [String: Any]?) -> Int? {
    (response?["result"] as? [String: Any])?["seq"] as? Int
  }

  private func event(_ response: [String: Any]?) -> [String: Any]? {
    (response?["result"] as? [String: Any])?["event"] as? [String: Any]
  }

  private func currentSeq(_ wire: ControlWire, id: Int) -> Int {
    seq(wire.request(id: id, method: "list_workspaces")) ?? -1
  }

  private func armWait(_ wire: ControlWire, id: Int, params: [String: Any] = [:]) {
    wire.send(["jsonrpc": "2.0", "id": id, "method": "wait_for_event", "params": params])
    wire.barrier()
  }

  private func done(_ tabId: Int, message: String? = nil, sessionId: String? = nil) -> ControlEvent
  {
    .agentState(tabId: tabId, state: "done", message: message, sessionId: sessionId)
  }

  func testEveryEventCarriesTheNextSeqOnOneCounter() {
    let wire = startWire(target: FakeControlTarget())
    var previous = currentSeq(wire, id: 1)
    let events: [ControlEvent] = [
      done(8201), .title(tabId: 8202, title: "t"), .pwd(tabId: 8203, path: "/p"),
      .tabClosed(tabId: 8204),
    ]

    for (index, next) in events.enumerated() {
      armWait(wire, id: 10 + index, params: ["tabId": next.tabId])
      ControlServer.shared.emit(next)
      let response = wire.nextResponse()

      let assigned = event(response)?["seq"] as? Int ?? -1
      XCTAssertGreaterThan(
        assigned, previous, "\(next.kind) にも同じ 1 本のカウンタで前より大きい seq が振られる")
      XCTAssertEqual(seq(response), assigned, "イベントで完結した応答の seq はそのイベントの seq")
      previous = assigned
    }
  }

  func testSuccessResponsesCarryTheHistoryPositionAndErrorsDoNot() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let start = currentSeq(wire, id: 1)
    let tab = fake.tabId

    let successes: [(String, [String: Any])] = [
      ("list_tabs", [:]),
      ("send_text", ["tabId": tab, "text": "hi"]),
      ("send_key", ["tabId": tab, "key": "enter"]),
      ("spawn", [:]),
      ("spawn_agent", ["command": "codex"]),
    ]
    var position = start
    for (index, entry) in successes.enumerated() {
      let seq = seq(wire.request(id: 10 + index, method: entry.0, params: entry.1)) ?? -1
      XCTAssertGreaterThanOrEqual(
        seq, position, "\(entry.0) の成功応答は最上位に応答時点の seq を持つ（履歴位置は戻らない）")
      position = seq
    }

    ControlServer.shared.emit(done(8205))
    XCTAssertGreaterThan(
      currentSeq(wire, id: 20), position, "イベントが起きた後の応答は進んだ履歴位置を刻む")

    let failure = wire.request(id: 21, method: "send_text", params: ["tabId": tab])
    XCTAssertNotNil(failure?["error"], "前提: -32602 の失敗応答")
    XCTAssertNil(failure?["seq"], "エラー応答の最上位に seq は載らない")
    XCTAssertNil(
      (failure?["error"] as? [String: Any])?["seq"], "エラー応答の error の中にも seq は載らない")
  }

  func testAgentStateEventCarriesMessageAndSessionIdWhenReported() {
    let wire = startWire(target: FakeControlTarget())

    armWait(wire, id: 1, params: ["tabId": 8206])
    ControlServer.shared.emit(done(8206, message: "終わりました", sessionId: "sess-8206"))
    let full = event(wire.nextResponse())
    XCTAssertEqual(full?["message"] as? String, "終わりました", "報告の文言がイベントに載る")
    XCTAssertEqual(full?["sessionId"] as? String, "sess-8206", "報告の session id がイベントに載る")

    armWait(wire, id: 2, params: ["tabId": 8206])
    ControlServer.shared.emit(done(8206))
    let bare = event(wire.nextResponse())
    XCTAssertEqual(bare?["value"] as? String, "done", "前提: 同じ tab の agent_state")
    XCTAssertNil(bare?["message"], "文言の無い報告は message キーを持たない")
    XCTAssertNil(bare?["sessionId"], "session id の無い報告は sessionId キーを持たない")
  }

  func testAfterReplaysAnEventThatAlreadyHappenedWithoutWaiting() {
    let wire = startWire(target: FakeControlTarget())
    let before = currentSeq(wire, id: 1)

    ControlServer.shared.emit(done(8207))
    ControlServer.shared.emit(.pwd(tabId: 8208, path: "/later"))
    let latest = currentSeq(wire, id: 2)

    let response = wire.request(
      id: 3, method: "wait_for_event", params: ["after": before, "tabId": 8207])

    XCTAssertEqual(event(response)?["tabId"] as? Int, 8207, "既に起きたイベントで即返る")
    let replayed = event(response)?["seq"] as? Int ?? -1
    XCTAssertGreaterThan(replayed, before, "返るのは after より後のイベント")
    XCTAssertEqual(seq(response), replayed, "応答の seq は返したイベントの seq")
    XCTAssertLessThan(
      replayed, latest, "応答の seq は最新ではない（最新に化けると次の after で pwd を取りこぼす）")

    ControlServer.shared.emit(done(8207))
    wire.barrier()
  }

  func testAfterWithoutAPastMatchWaitsForTheNextEvent() {
    let wire = startWire(target: FakeControlTarget())
    ControlServer.shared.emit(
      .agentState(tabId: 8210, state: "working", message: nil, sessionId: nil))
    let before = currentSeq(wire, id: 1)

    armWait(wire, id: 2, params: ["after": before, "tabId": 8210, "value": "done"])
    ControlServer.shared.emit(done(8210))
    let response = wire.nextResponse()

    XCTAssertEqual(response?["id"] as? Int, 2, "履歴に一致が無ければ待機を張って後続で起きる")
    XCTAssertGreaterThan(event(response)?["seq"] as? Int ?? -1, before)
  }

  func testAfterBeyondTheLatestSeqIsRejectedWithoutArming() {
    let wire = startWire(target: FakeControlTarget())
    let latest = currentSeq(wire, id: 1)

    XCTAssertEqual(
      errorCode(
        wire.request(id: 2, method: "wait_for_event", params: ["after": latest + 100_000])),
      -32602, "最新より大きい after は -32602")

    ControlServer.shared.emit(.pwd(tabId: 8211, path: "/x"))
    wire.barrier()
  }

  func testAfterOlderThanRetainedHistoryIsEvicted() {
    let wire = startWire(target: FakeControlTarget())
    let old = currentSeq(wire, id: 1)
    let capacity = 4096
    for _ in 0...capacity { ControlServer.shared.emit(.pwd(tabId: 8212, path: "/flood")) }
    let latest = currentSeq(wire, id: 2)
    XCTAssertGreaterThanOrEqual(latest, old + capacity + 1, "前提: 容量 + 1 件以上を積んだ")

    let response = wire.request(id: 3, method: "wait_for_event", params: ["after": old])

    XCTAssertEqual(errorCode(response), -32006, "落ちた seq を指す after は -32006")
    XCTAssertEqual(
      (response?["error"] as? [String: Any])?["message"] as? String, "event history evicted",
      "message も契約の一部（クライアントが seq の取り直しを判断する）")
    let retained = latest - capacity + 1
    XCTAssertEqual(
      event(wire.request(id: 4, method: "wait_for_event", params: ["after": retained]))?["seq"]
        as? Int, retained + 1, "保持範囲の内側の after は replay できる")

    ControlServer.shared.emit(.pwd(tabId: 8212, path: "/after"))
    wire.barrier()
  }

  func testValueFilterWakesOnlyOnTheMatchingValue() {
    let wire = startWire(target: FakeControlTarget())
    armWait(wire, id: 1, params: ["tabId": 8214, "value": "done"])

    ControlServer.shared.emit(
      .agentState(tabId: 8214, state: "working", message: nil, sessionId: nil))
    ControlServer.shared.emit(.title(tabId: 8214, title: "done!"))
    wire.barrier()

    ControlServer.shared.emit(done(8214))
    let response = wire.nextResponse()
    XCTAssertEqual(response?["id"] as? Int, 1, "一致する value で起きる")
    XCTAssertEqual(event(response)?["value"] as? String, "done")
  }

  func testValueClearWakesOnTheReportDisappearance() {
    let wire = startWire(target: FakeControlTarget())
    armWait(wire, id: 1, params: ["tabId": 8215, "value": "clear"])

    ControlServer.shared.emit(done(8215))
    wire.barrier()

    ControlServer.shared.emit(.agentState(tabId: 8215, state: nil, message: nil, sessionId: nil))
    let response = wire.nextResponse()
    XCTAssertEqual(response?["id"] as? Int, 1, "報告の消滅で起きる")
    XCTAssertEqual(event(response)?["value"] as? String, "clear", "消滅は clear の語で運ばれる")
  }
}
