import Darwin
import Foundation
import OrbeTestSupport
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
    // prompt_agent が待機を arm していないことを、.promptOutcome 一致イベント送信＋barrier で確定させる。
    ControlServer.shared.emit(.agentState(tabId: hid, state: "done", message: nil, sessionId: nil))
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

  /// `spawn` と制御キュー即応答の未知メソッドを 1 回の書込みで送り、main を回さずに後続応答を読んで
  /// `spawn` の main hop が main キューへ積まれた状態を作る。
  private func enqueueInflightSpawn(target: FakeControlTarget) -> Int32 {
    ControlServer.shared.target = target
    var fds: [Int32] = [-1, -1]
    XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
    var on: Int32 = 1
    for fd in fds {
      setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }
    _ = fcntl(fds[0], F_SETFL, fcntl(fds[0], F_GETFL) | O_NONBLOCK)
    ControlServer.shared.adopt(fd: fds[1])

    let payload =
      Data(
        """
        {"jsonrpc":"2.0","id":1,"method":"spawn","params":{}}
        {"jsonrpc":"2.0","id":2,"method":"__probe_unknown__","params":{}}
        """.utf8) + Data([0x0A])
    payload.withUnsafeBytes { raw in
      _ = Darwin.write(fds[0], raw.baseAddress!, raw.count)
    }
    var buf = [UInt8](repeating: 0, count: 512)
    XCTAssertTrue(
      sleepUntil(2) { Darwin.read(fds[0], &buf, buf.count) > 0 },
      "未知メソッドの同期エラー応答が届き、直前の spawn が main キューに積まれる")
    return fds[0]
  }

  /// `ControlServer.stop()` は `target` を同期解除し、main キュー滞留中のインフライト RPC を実行しない。
  func testControlServerStopClearsTargetAndDropsInflightMainQueueRPC() {
    defer { ControlServer.shared.target = nil }

    let stoppedFake = FakeControlTarget()
    let stoppedFD = enqueueInflightSpawn(target: stoppedFake)
    defer { Darwin.close(stoppedFD) }
    ControlServer.shared.stop()
    XCTAssertNil(ControlServer.shared.target, "stop() が target を同期で nil 解除する")
    nextTurn()
    XCTAssertTrue(stoppedFake.spawns.isEmpty, "stop() 前に main へ積まれた RPC は実行されない")

    // 対の確認: stop() を呼ばずに同じ手順で nextTurn() すれば spawn が実行される。
    let runningFake = FakeControlTarget()
    let runningFD = enqueueInflightSpawn(target: runningFake)
    defer {
      Darwin.close(runningFD)
      ControlServer.shared.stop()
    }
    nextTurn()
    XCTAssertEqual(runningFake.spawns.count, 1, "対: stop() なしでは同じ時点で spawn が実行される")
  }

  /// `ControlServer.stop()` は自身が `bind` した `(st_dev, st_ino)` かつ `S_ISSOCK` のソケットだけを
  /// 1 回だけ `unlink` し、2 回目の `stop()` や別インスタンスが張り直したソケットを誤削除しないことを守る。
  func testControlServerStopUnlinksOnlyOwnedSocketIdentity() throws {
    let server = ControlServer.shared
    let path = server.socketPath
    XCTAssertFalse(path.isEmpty)
    server.stop()
    defer {
      server.stop()
      unlink(path)
    }

    let fake = FakeControlTarget()
    server.start(target: fake)
    server.queue.sync {}
    XCTAssertTrue(FileManager.default.fileExists(atPath: path), "start 後にソケットが作られる")

    // 1 回目の stop() は自身が bind したソケットを削除し所有権を消費する。
    server.stop()
    XCTAssertFalse(FileManager.default.fileExists(atPath: path), "初回 stop() で所有ソケットを削除")

    // 待機中に後継インスタンスが同一パスへ別ソケットを bind した場合、2 回目の stop() は消さない。
    let otherFD = try bindUnixSocket(at: path)
    defer { Darwin.close(otherFD) }
    server.stop()
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: path),
      "所有権消費後の 2 回目 stop() は後継インスタンスのソケットを削除しない")
    unlink(path)

    // 稼働中に同一パスが別ソケットへ差し替わった場合も、(st_dev, st_ino) 不一致のため削除しない。
    server.start(target: fake)
    server.queue.sync {}
    XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    unlink(path)
    let replacementFD = try bindUnixSocket(at: path)
    defer { Darwin.close(replacementFD) }
    server.stop()
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: path),
      "inode 不一致の差し替わりソケットは stop() で削除しない")
  }

  private func bindUnixSocket(at path: String) throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EMFILE) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = path.utf8CString
    withUnsafeMutablePointer(to: &addr.sun_path) { raw in
      raw.withMemoryRebound(to: CChar.self, capacity: 104) { dst in
        bytes.withUnsafeBufferPointer { src in
          dst.update(from: src.baseAddress!, count: min(src.count, 104))
        }
      }
    }
    let len = socklen_t(MemoryLayout<sockaddr_un>.size)
    let rc = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, len) }
    }
    guard rc == 0 else {
      Darwin.close(fd)
      throw POSIXError(.EADDRINUSE)
    }
    return fd
  }
}
