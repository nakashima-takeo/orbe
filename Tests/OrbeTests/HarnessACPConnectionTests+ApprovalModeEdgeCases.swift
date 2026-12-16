import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessACPConnection` の承認モード確認状態分離（#1）および
/// 終了済み／クローズ中接続に対するキャッシュ一致省略遮断（#2）を守る。
extension HarnessACPConnectionTests {
  /// `invalidResponse` や `mode` 欠落応答（`configOptions: []`）の直後は確認済み現在値が未確認になり、
  /// `isCurrentApprovalMode` が旧キャッシュで `true`（fail-open）にならず、
  /// `lastKnownModeOption` を保持したままロールバック RPC が省略されず実送信される。
  func testInvalidResponseAndMissingModeInvalidateConfirmedModeWhileKeepingOptionDefinition() throws
  {
    let rpcLog = TestScratch.caseDir.appendingPathComponent("acp-mode-edge-rpc.log").path
    let script = try makeEdgeCaseModeScript(rpcLogPath: rpcLog)

    // 1. invalidResponse 後は確認済み値が nil になり、旧値 default への復帰でも RPC を省略せず送信する。
    _ = unlink(rpcLog)
    let invalidConn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          executable: script, arguments: ["invalid-once"], preferredApprovalModes: ["default"]),
        events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(invalidConn) }
    XCTAssertEqual(invalidConn.confirmedApprovalMode, "default")
    XCTAssertTrue(invalidConn.isCurrentApprovalMode(in: ["default"]))

    do {
      _ = try HarnessTestSupport.awaitResult {
        try await invalidConn.applyApprovalMode(preferredModes: ["bypassPermissions"])
      }
      XCTFail("invalidResponse は失敗するべき")
    } catch HarnessACPError.invalidResponse {
      // 期待どおり
    }
    XCTAssertNil(invalidConn.confirmedApprovalMode, "invalidResponse 後は確認済み現在値を未確認へ落とす")
    XCTAssertFalse(
      invalidConn.isCurrentApprovalMode(in: ["default"]),
      "invalidResponse 後に旧キャッシュで isCurrentApprovalMode == true（fail-open）にしない")

    let recovered = try HarnessTestSupport.awaitResult {
      try await invalidConn.applyApprovalMode(preferredModes: ["default"])
    }
    XCTAssertEqual(recovered, .applied(requested: "default", actual: "default"))
    XCTAssertEqual(invalidConn.confirmedApprovalMode, "default")
    XCTAssertEqual(readNonEmptyLines(atPath: rpcLog), ["bypassPermissions", "default"])

    // 2. configOptions: []（mode 欠落）後も lastKnownModeOption が残り、単一候補ロールバック RPC を送信できる。
    _ = unlink(rpcLog)
    let emptyConn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          executable: script, arguments: ["empty-once"], preferredApprovalModes: ["default"]),
        events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(emptyConn) }

    do {
      _ = try HarnessTestSupport.awaitResult {
        try await emptyConn.applyApprovalMode(preferredModes: ["bypassPermissions"])
      }
      XCTFail("単一候補での mode 欠落応答は approvalModeUnavailable で失敗するべき")
    } catch HarnessACPError.approvalModeUnavailable {
      // 期待どおり
    }
    XCTAssertNil(emptyConn.confirmedApprovalMode)
    XCTAssertFalse(emptyConn.isCurrentApprovalMode(in: ["default"]))
    XCTAssertTrue(
      emptyConn.hasSupportedApprovalMode(in: ["default"]),
      "mode 欠落応答後も lastKnownModeOption を保持する")

    let emptyRecovered = try HarnessTestSupport.awaitResult {
      try await emptyConn.applyApprovalMode(preferredModes: ["default"])
    }
    XCTAssertEqual(emptyRecovered, .applied(requested: "default", actual: "default"))
    XCTAssertEqual(readNonEmptyLines(atPath: rpcLog), ["bypassPermissions", "default"])
  }

  /// 終了済み（`exited`）およびクローズ中（`closing`）の接続では、キャッシュ済みモードが
  /// 切替先候補と一致していても省略成功を返さず `.processExited` / `.connectionClosed` を投げる。
  func testApplyApprovalModeRejectsExitedAndClosingConnectionEvenWhenCachedModeMatches() throws {
    try verifyExitedConnectionRejectsCachedApprovalModeMatch()
    try verifyClosingConnectionRejectsCachedApprovalModeMatch()
  }

  // MARK: - Helpers

  private func verifyExitedConnectionRejectsCachedApprovalModeMatch() throws {
    let dir = TestScratch.caseDir
    let pidPath = dir.appendingPathComponent("acp-exited.pid").path
    let script = try makeSignalGatedAgyModeScript(pidPath: pidPath, termFlag: nil, allowExit: nil)
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          executable: script, preferredApprovalModes: ["auto", "accept-edits"]),
        events: HarnessTestSupport.makeEvents())
    }
    defer { HarnessTestSupport.closeConnection(conn) }
    let pid = try HarnessTestSupport.waitForPid(atPath: pidPath)
    XCTAssertEqual(conn.confirmedApprovalMode, "auto")

    _ = kill(pid, SIGKILL)
    pumpMain(until: { conn.hasExited }, timeout: 5.0, "プロセス終了が ioQueue で検知される")

    do {
      _ = try HarnessTestSupport.awaitResult {
        try await conn.applyApprovalMode(preferredModes: ["auto", "accept-edits", "default"])
      }
      XCTFail("終了済み接続でキャッシュ一致の成功を返してはならない")
    } catch HarnessACPError.processExited {
      // 期待どおり
    }
  }

  private func verifyClosingConnectionRejectsCachedApprovalModeMatch() throws {
    let dir = TestScratch.caseDir
    let pidPath = dir.appendingPathComponent("acp-closing.pid").path
    let termFlag = dir.appendingPathComponent("acp-closing.term").path
    let allowExit = dir.appendingPathComponent("acp-closing.allow").path
    let script = try makeSignalGatedAgyModeScript(
      pidPath: pidPath, termFlag: termFlag, allowExit: allowExit)
    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 0.2, exitWaitGrace: 1)
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          executable: script, preferredApprovalModes: ["auto", "accept-edits"],
          timing: longKill),
        events: HarnessTestSupport.makeEvents())
    }
    let pid = try HarnessTestSupport.waitForPid(atPath: pidPath)
    defer {
      FileManager.default.createFile(atPath: allowExit, contents: Data())
      _ = kill(pid, SIGKILL)
    }

    var closeDone = false
    Task { @MainActor in
      await conn.close()
      closeDone = true
    }
    pumpMain(
      until: { FileManager.default.fileExists(atPath: termFlag) }, timeout: 5.0,
      "conn.close() が SIGTERM 待機中の closing 状態へ入る")
    XCTAssertFalse(conn.hasExited)

    do {
      _ = try HarnessTestSupport.awaitResult {
        try await conn.applyApprovalMode(preferredModes: ["auto", "accept-edits", "default"])
      }
      XCTFail("クローズ中接続でキャッシュ一致の成功を返してはならない")
    } catch HarnessACPError.connectionClosed {
      // 期待どおり
    }

    FileManager.default.createFile(atPath: allowExit, contents: Data())
    pumpMain(until: { closeDone }, timeout: 5.0)
  }

  private func readNonEmptyLines(atPath path: String) -> [String] {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
    return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
  }

  private func makeEdgeCaseModeScript(rpcLogPath: String) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "acp_mode_edge_cases.py",
      body: """
        import json, sys
        arg = sys.argv[1]
        log_path = \(pythonLiteral(rpcLogPath))
        triggered = False
        cur = "default"
        vals = ["default", "auto", "bypassPermissions"]
        def opt(v):
          return {"id":"mode","name":"Mode","category":"mode","type":"select","currentValue":v,
                  "options":[{"value":x,"name":x} for x in vals]}
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
              "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}}), flush=True)
          elif m == "session/new":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1",
              "configOptions":[opt(cur)]}}), flush=True)
          elif m == "session/set_config_option":
            val = msg["params"]["value"]
            with open(log_path, "a") as f: f.write(val + "\\n")
            if arg == "invalid-once" and not triggered:
              triggered = True
              print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"configOptions":"bad"}}), flush=True)
            elif arg == "empty-once" and not triggered:
              triggered = True
              print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"configOptions":[]}}), flush=True)
            else:
              cur = val
              print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"configOptions":[opt(cur)]}}), flush=True)
        """)
  }

  private func makeSignalGatedAgyModeScript(
    pidPath: String, termFlag: String?, allowExit: String?
  ) throws -> String {
    let termLit = termFlag.map(pythonLiteral) ?? "None"
    let allowLit = allowExit.map(pythonLiteral) ?? "None"
    return try HarnessTestSupport.makePythonScript(
      named: "acp_agy_signal_\(termFlag == nil ? "exit" : "close").py",
      body: """
        import json, os, signal, sys, time
        \(HarnessTestSupport.signalSafeStdinReader)
        def write_atomic(path, text):
          if not path: return
          with open(path + ".tmp", "w") as f: f.write(text)
          os.replace(path + ".tmp", path)
        write_atomic(\(pythonLiteral(pidPath)), str(os.getpid()))
        term_path, allow_path = \(termLit), \(allowLit)
        def on_term(_sig, _frame):
          write_atomic(term_path, "1")
          while allow_path and not os.path.exists(allow_path): time.sleep(0.01)
          os._exit(0)
        if term_path or allow_path:
          signal.signal(signal.SIGTERM, on_term)
        opt = {"id":"mode","name":"Mode","category":"mode","type":"select","currentValue":"auto",
               "options":[{"value":v,"name":v} for v in ["default","auto","accept-edits"]]}
        for line in iter_stdin_lines():
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
              "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}}), flush=True)
          elif m == "session/new":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1",
              "configOptions":[opt]}}), flush=True)
        """)
  }
}
