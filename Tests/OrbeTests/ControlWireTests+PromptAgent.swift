import Foundation
import XCTest

@testable import Orbe

extension ControlWireTests {
  private func result(_ response: [String: Any]?) -> [String: Any]? {
    response?["result"] as? [String: Any]
  }

  private func errorMessage(_ response: [String: Any]?) -> String? {
    (response?["error"] as? [String: Any])?["message"] as? String
  }

  private func prompt(
    _ wire: ControlWire, id: Int, tabId: Int, text: String = "hello", extra: [String: Any] = [:]
  ) {
    var params: [String: Any] = ["tabId": tabId, "text": text]
    for (key, value) in extra { params[key] = value }
    wire.send(["jsonrpc": "2.0", "id": id, "method": "prompt_agent", "params": params])
    wire.barrier()
  }

  private func state(_ tabId: Int, _ state: String?, message: String? = nil) -> ControlEvent {
    .agentState(tabId: tabId, state: state, message: message, sessionId: nil)
  }

  func testPromptDeliversTextAndAnswersWithTheFirstStoppingState() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let tab = fake.tabId

    prompt(wire, id: 1, tabId: tab, text: "explain this")
    XCTAssertEqual(fake.prompts.last?.tabId, tab, "tabId が名前どおり target へ届く")
    XCTAssertEqual(fake.prompts.last?.text, "explain this", "text が名前どおり target へ届く")

    ControlServer.shared.emit(state(tab, "working"))
    wire.barrier()
    ControlServer.shared.emit(state(tab, "idle"))
    wire.barrier()

    let before = latestSeq(wire, id: 2) ?? -1
    ControlServer.shared.emit(state(tab, "done", message: "here is the answer"))
    let response = wire.nextResponse()
    XCTAssertEqual(response?["id"] as? Int, 1, "prompt_agent を送った id で応答が返る")
    XCTAssertEqual(result(response)?["state"] as? String, "done")
    XCTAssertEqual(result(response)?["message"] as? String, "here is the answer", "done の文言は最終応答")
    let seq = result(response)?["seq"] as? Int ?? -1
    XCTAssertGreaterThan(seq, before, "seq は返した done イベントの seq（送信前の位置より後）")
    XCTAssertLessThanOrEqual(seq, latestSeq(wire, id: 3) ?? -1, "seq は履歴の中の位置")
  }

  func testPromptAnswersWaitingAndClear() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)
    let tab = fake.tabId

    prompt(wire, id: 1, tabId: tab)
    ControlServer.shared.emit(state(tab, "waiting", message: "続けますか"))
    let waiting = result(wire.nextResponse())
    XCTAssertEqual(waiting?["state"] as? String, "waiting")
    XCTAssertEqual(waiting?["message"] as? String, "続けますか", "waiting の文言は質問文")

    prompt(wire, id: 2, tabId: tab)
    ControlServer.shared.emit(state(tab, nil))
    let clear = result(wire.nextResponse())
    XCTAssertEqual(clear?["state"] as? String, "clear", "報告の消滅は clear（イベントの value と同じ語）")
  }

  func testPromptOmitsMessageWhenTheReportCarriedNone() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    prompt(wire, id: 1, tabId: fake.tabId)
    ControlServer.shared.emit(state(fake.tabId, "done"))
    let done = result(wire.nextResponse())

    XCTAssertEqual(done?["state"] as? String, "done", "前提: done で返っている")
    XCTAssertNil(done?["message"], "文言が無ければ message キーを落とす")
  }

  func testTransitionRightAfterSendingIsNotMissed() {
    let fake = FakeControlTarget()
    let tab = fake.tabId
    fake.promptSideEffect = {
      DispatchQueue.main.async {
        ControlServer.shared.emit(self.state(tab, "done", message: "fast"))
      }
    }
    let wire = startWire(target: fake)

    let response = wire.request(
      id: 1, method: "prompt_agent", params: ["tabId": tab, "text": "x"])

    XCTAssertEqual(result(response)?["state"] as? String, "done", "送信直後の done で返る（時間切れにならない）")
    XCTAssertEqual(result(response)?["message"] as? String, "fast")
  }

  func testPromptIgnoresOtherTabs() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    prompt(wire, id: 1, tabId: fake.tabId)
    ControlServer.shared.emit(state(fake.tabId + 1, "done"))
    ControlServer.shared.emit(.tabClosed(tabId: fake.tabId + 1))
    wire.barrier()
  }

  func testTabClosedWhilePromptingIsAnError() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    prompt(wire, id: 1, tabId: fake.tabId)
    ControlServer.shared.emit(.tabClosed(tabId: fake.tabId))
    let response = wire.nextResponse()

    XCTAssertEqual(errorCode(response), -32004, "タブの消滅は state ではなくエラー")
    XCTAssertEqual(errorMessage(response), "tab closed")
  }

  func testPromptTimeoutAnswersTimedOut() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    let response = wire.request(
      id: 1, method: "prompt_agent", params: ["tabId": fake.tabId, "text": "x", "timeoutMs": 50])

    XCTAssertEqual(result(response)?["timedOut"] as? Bool, true, "時間切れは timedOut:true（エラーにしない）")
    XCTAssertEqual(fake.prompts.count, 1, "時間切れでも送信自体は済んでいる")
  }

  func testInvalidTimeoutIsRejectedBeforeSending() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    let response = wire.request(
      id: 1, method: "prompt_agent", params: ["tabId": fake.tabId, "text": "x", "timeoutMs": 0])

    XCTAssertEqual(errorCode(response), -32602)
    XCTAssertTrue(fake.prompts.isEmpty, "弾いた要求は target へ届いていない（何も送らない）")
  }

  func testUnknownTabIsNotFoundWithoutSending() {
    let fake = FakeControlTarget()
    let wire = startWire(target: fake)

    let response = wire.request(
      id: 1, method: "prompt_agent", params: ["tabId": fake.tabId + 1, "text": "x"])

    XCTAssertEqual(errorCode(response), -32004)
    XCTAssertEqual(errorMessage(response), "tab not found")
    XCTAssertTrue(fake.prompts.isEmpty, "解決できない宛先には送らない")
  }

  func testDomainRefusalIsAnsweredWithoutArmingAWait() {
    let fake = FakeControlTarget()
    fake.domainFailure = ControlError(
      code: -32000, message: "agent busy (state: working; answer a waiting agent with send_key)")
    let wire = startWire(target: fake)

    let response = wire.request(
      id: 1, method: "prompt_agent", params: ["tabId": fake.tabId, "text": "x"])
    XCTAssertEqual(errorCode(response), -32000, "target のコードをそのまま出す")
    XCTAssertEqual(
      errorMessage(response), "agent busy (state: working; answer a waiting agent with send_key)",
      "理由の文言も素通し（利用側が send_key へ切り替える手掛かり）")

    ControlServer.shared.emit(state(fake.tabId, "done"))
    wire.barrier()
  }

  private func latestSeq(_ wire: ControlWire, id: Int) -> Int? {
    result(wire.request(id: id, method: "list_workspaces"))?["seq"] as? Int
  }
}
