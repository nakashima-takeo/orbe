import Foundation
import XCTest

@testable import Orbe

/// 制御 API（`control.sock`）のハーネスタブ宛契約——端末専用 6 動詞の `-32000 "tab is not a terminal"` 拒否・
/// 副作用および待機 arm 非発生・引数検証順・`completion_accept` 未接続 `-32004`・無応答 2 動詞の破棄を守る。
///
/// 壊れると何が起きるか。ハーネスタブへの端末命令で状態破壊や `prompt_agent` のタイムアウト待ちが起きる。
/// 引数不備（`-32602`）が能力不足（`-32000`）に化ける。無応答補完動詞がエラー行を積んで accept fd を詰まらせる。
extension ControlWireTests {
  private func assertError(
    _ response: [String: Any]?,
    code: Int,
    message: String? = nil,
    _ label: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let err = response?["error"] as? [String: Any]
    XCTAssertEqual(err?["code"] as? Int, code, "\(label): code", file: file, line: line)
    if let message {
      XCTAssertEqual(
        err?["message"] as? String, message, "\(label): message", file: file, line: line)
    }
  }

  /// 端末専用（応答あり）6 動詞はハーネスタブを `-32000 "tab is not a terminal"` で拒否し、副作用も待機登録も起こさない。
  func testTerminalOnlyVerbsRejectHarnessTabWithNotATerminalWithoutSideEffects() {
    let fake = FakeControlTarget()
    let hid = fake.harnessTabId
    let w = startWire(target: fake)

    let cases: [(method: String, params: [String: Any])] = [
      ("get_tab_text", ["tabId": hid]),
      ("send_text", ["tabId": hid, "text": "ls"]),
      ("send_key", ["tabId": hid, "key": "enter"]),
      ("prompt_agent", ["tabId": hid, "text": "hello", "timeoutMs": 5000]),
      ("report_agent", ["tabId": hid, "agent": "claude", "state": "working"]),
      ("completion_accept", ["tabId": hid]),
    ]
    for (i, item) in cases.enumerated() {
      let res = w.request(id: i + 1, method: item.method, params: item.params)
      assertError(res, code: -32000, message: "tab is not a terminal", item.method)
    }
    XCTAssertTrue(fake.reportedAgents.isEmpty, "report_agent は target を呼ばない")
    XCTAssertTrue(fake.prompts.isEmpty, "prompt_agent は送信しない")
    // prompt_agent が待機を arm していないことを、後続イベント送信＋barrier で確定させる。
    ControlServer.shared.emit(.agentState(tabId: hid, state: "idle", message: nil, sessionId: nil))
    w.barrier()
  }

  /// 端末専用 6 動詞は型違い・残余必須/不正値（`-32602`）を `-32000 "tab is not a terminal"` より先に返す。
  /// `completion_accept` はウィンドウ未接続時も `-32004` を返す。
  func testTerminalOnlyVerbsValidateTypesAndRequiredArgsBeforeNotATerminal() {
    let fake = FakeControlTarget()
    let hid = fake.harnessTabId
    let w = startWire(target: fake)

    struct ArgCase {
      let label: String
      let method: String
      let params: [String: Any]
    }
    let cases: [ArgCase] = [
      ArgCase(
        label: "get_tab_text 型違い", method: "get_tab_text",
        params: ["tabId": hid, "scrollback": "yes"]),
      ArgCase(label: "send_text 型違い", method: "send_text", params: ["tabId": hid, "text": 123]),
      ArgCase(label: "send_text text 欠落", method: "send_text", params: ["tabId": hid]),
      ArgCase(label: "send_key 型違い", method: "send_key", params: ["tabId": hid, "key": 123]),
      ArgCase(label: "send_key key 欠落", method: "send_key", params: ["tabId": hid]),
      ArgCase(
        label: "send_key key 不正", method: "send_key", params: ["tabId": hid, "key": "nosuchkey"]),
      ArgCase(
        label: "report_agent 型違い", method: "report_agent",
        params: ["tabId": hid, "agent": 1, "state": "idle"]),
      ArgCase(
        label: "report_agent state 欠落", method: "report_agent",
        params: ["tabId": hid, "agent": "claude"]),
      ArgCase(label: "prompt_agent text 欠落", method: "prompt_agent", params: ["tabId": hid]),
      ArgCase(
        label: "prompt_agent timeoutMs 0", method: "prompt_agent",
        params: ["tabId": hid, "text": "hi", "timeoutMs": 0]),
      ArgCase(
        label: "completion_accept 型違い", method: "completion_accept",
        params: ["tabId": hid, "advance": "yes"]),
    ]
    for (i, item) in cases.enumerated() {
      let res = w.request(id: i + 1, method: item.method, params: item.params)
      assertError(res, code: -32602, item.label)
    }

    w.teardown()
    let noWindow = startWireWithoutTarget()
    let res = noWindow.request(id: 99, method: "completion_accept", params: ["tabId": hid])
    assertError(res, code: -32004, message: "tab not found", "completion_accept 未接続")
  }

  /// `completion_update` / `completion_end` はハーネスタブ宛でも無応答で破棄する。
  func testSilentCompletionVerbsIgnoreHarnessTabWithoutResponse() {
    let fake = FakeControlTarget()
    let hid = fake.harnessTabId
    let w = startWire(target: fake)

    w.send([
      "jsonrpc": "2.0", "id": 1, "method": "completion_update",
      "params": ["tabId": hid, "buffer": "git ", "cursor": 4],
    ])
    w.send([
      "jsonrpc": "2.0", "id": 2, "method": "completion_end",
      "params": ["tabId": hid],
    ])
    w.barrier()  // 無応答 2 件の後に barrier 応答がそのまま返る
  }
}
