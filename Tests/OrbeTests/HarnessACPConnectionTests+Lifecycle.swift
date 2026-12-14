import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessACPConnection` の起動キャンセル・許可要求取消終端・異常 JSON 応答・プロセスグループ寿命を守る。
extension HarnessACPConnectionTests {
  /// `start()` ハンドシェイク中の `Task` キャンセルがハングせず `CancellationError` で子と孫を回収し `onExit` を発火しない。
  func testStartCancellationTerminatesChildWithoutOnExit() throws {
    let pidFile = TestScratch.caseDir.appendingPathComponent("grandchild.pid").path
    let queue = DispatchQueue(label: "test.harness.startcancel")
    let exited = LockedBox(false)
    let result = LockedBox<Result<Void, Error>?>(nil)

    let task = Task {
      do {
        let conn = try await HarnessACPConnection.start(
          HarnessTestSupport.makeOptions(
            arguments: ["--no-connect", "--spawn-grandchild", pidFile],
            deliveryQueue: queue,
            timing: HarnessTestSupport.shortTiming
          ),
          events: HarnessTestSupport.makeEvents(onExit: { _ in exited.set(true) })
        )
        await conn.close()
        result.set(.success(()))
      } catch {
        result.set(.failure(error))
      }
    }

    let grandPid = try HarnessTestSupport.waitForPid(atPath: pidFile)
    defer { _ = kill(grandPid, SIGKILL) }
    task.cancel()

    pumpMain(until: { result.get() != nil }, "start() キャンセルがハングせず完了する")
    if case .failure(let error) = result.get() {
      XCTAssertTrue(error is CancellationError, "CancellationError を期待したが \(error) だった")
    } else {
      XCTFail("キャンセルした start() が成功した")
    }
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(grandPid), "孫プロセスも回収される")
    HarnessTestSupport.drainQueue(queue)
    XCTAssertFalse(
      exited.get(),
      "start() キャンセル時は onExit を発火しない（対: testDeliveryOrderAndReentrancyOnDeliveryQueue）"
    )
  }

  /// `cancel()` とエージェント発 `$/cancel_request` が保留許可に `cancelled` を 1 回だけ返し遅延結果を破棄する。
  func testCancelAndServerCancelRequestReplyOnceAndDropLatePermission() throws {
    let logPath = TestScratch.caseDir.appendingPathComponent("perm-log.jsonl").path
    let script = try makePermissionCancelScript(logPath: logPath)
    let p1Gate = AsyncGate()
    let p2Gate = AsyncGate()
    let gotChunks = LockedBox<Set<String>>([])
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(executable: script),
        events: HarnessTestSupport.makeEvents(
          onUpdate: { update in
            if case .agentMessageChunk(let text) = update { gotChunks.mutate { $0.insert(text) } }
          },
          onPermission: { req in
            let gate = req.toolCall.toolCallId == "t1" ? p1Gate : p2Gate
            _ = await gate.wait(resumeOnCancel: false)
            return .selected(optionId: "late-allow")
          }
        )
      )
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    Task { _ = try? await conn.prompt("client_cancel") }
    pumpMain(until: { p1Gate.hasEntered }, "p1 の onPermission が開始する")
    conn.cancel()
    pumpMain(until: { p1Gate.wasCancelled && gotChunks.get().contains("got:p1") })
    p1Gate.release()

    Task { _ = try? await conn.prompt("server_cancel") }
    pumpMain(until: { p2Gate.hasEntered }, "p2 の onPermission が開始する")
    _ = try HarnessTestSupport.awaitResult { try await conn.prompt("server_cancel_trigger") }
    pumpMain(until: { p2Gate.wasCancelled && gotChunks.get().contains("got:p2") })
    p2Gate.release()

    // 遅延 onPermission 戻り値の破棄を確定させるため、同一 stdin 経路で finish 往復を barrier にする。
    _ = try HarnessTestSupport.awaitResult { try await conn.prompt("finish") }
    HarnessTestSupport.closeConnection(conn)

    let lines = try String(contentsOfFile: logPath, encoding: .utf8)
      .split(separator: "\n")
      .compactMap { HarnessJSONValue.parse(line: Data($0.utf8)) }
    let p1Replies = lines.filter { $0["id"]?.stringValue == "p1" }
    let p2Replies = lines.filter { $0["id"]?.stringValue == "p2" }
    XCTAssertEqual(p1Replies.count, 1, "cancel() 後の遅延戻り値で二重返信しない")
    XCTAssertEqual(p1Replies.first?["result"]?["outcome"]?["outcome"]?.stringValue, "cancelled")
    XCTAssertEqual(p2Replies.count, 1, "$/cancel_request 後の遅延戻り値で二重返信しない")
    XCTAssertEqual(p2Replies.first?["result"]?["outcome"]?["outcome"]?.stringValue, "cancelled")
  }

  private func makePermissionCancelScript(logPath: String) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "perm_cancel.py",
      body: """
        import json, sys
        log = open(\(pythonLiteral(logPath)), "w", buffering=1)
        def send(obj): print(json.dumps(obj), flush=True)
        for line in sys.stdin:
          msg = json.loads(line)
          m = msg.get("method")
          if m == "initialize":
            caps = {"sessionCapabilities":{"resume":{},"systemPrompt":{}}}
            send({"jsonrpc":"2.0","id":msg["id"],"result":{"protocolVersion":1,"agentCapabilities":caps}})
          elif m == "session/new":
            send({"jsonrpc":"2.0","id":msg["id"],"result":{"sessionId":"s1"}})
          elif m == "session/prompt":
            pid = msg["id"]
            text = msg["params"]["prompt"][0]["text"]
            if text == "client_cancel":
              send({"jsonrpc":"2.0","id":"p1","method":"session/request_permission",
                "params":{"sessionId":"s1","toolCall":{"toolCallId":"t1","title":"c1"},"options":[]}})
            elif text == "server_cancel":
              send({"jsonrpc":"2.0","id":"p2","method":"session/request_permission",
                "params":{"sessionId":"s1","toolCall":{"toolCallId":"t2","title":"c2"},"options":[]}})
            elif text == "server_cancel_trigger":
              send({"jsonrpc":"2.0","method":"$/cancel_request","params":{"requestId":"p2"}})
              send({"jsonrpc":"2.0","id":pid,"result":{"stopReason":"end_turn"}})
            elif text == "finish":
              send({"jsonrpc":"2.0","id":pid,"result":{"stopReason":"end_turn"}})
          elif m == "session/cancel":
            log.write(json.dumps({"event":"session_cancel"}) + "\\n")
          elif "id" in msg and ("result" in msg or "error" in msg):
            log.write(json.dumps(msg) + "\\n")
            if msg["id"] in ("p1", "p2"):
              upd = {"sessionUpdate":"agent_message_chunk",
                     "content":{"type":"text","text":"got:" + str(msg["id"])}}
              send({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1","update":upd}})
        """
    )
  }

  /// 不正 JSON・配列 batch・未知 request に規定の JSON-RPC エラーを返し、空行や未知通知後も接続を維持する。
  func testIncomingMalformedJsonBatchAndUnknownRequestErrors() throws {
    let errLog = TestScratch.caseDir.appendingPathComponent("errors.jsonl").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "bad_json.py",
      body: """
        import json, sys
        log = open(\(pythonLiteral(errLog)), "w", buffering=1)
        def send(obj):
          print(json.dumps(obj), flush=True)
        for line in sys.stdin:
          msg = json.loads(line)
          m = msg.get("method")
          if m == "initialize":
            send({"jsonrpc":"2.0","id":msg["id"],"result":{"protocolVersion":1,
              "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}})
          elif m == "session/new":
            send({"jsonrpc":"2.0","id":msg["id"],"result":{"sessionId":"s1"}})
          elif m == "session/prompt":
            text = msg["params"]["prompt"][0]["text"]
            if text == "probe":
              print("   \\t", flush=True)
              print("{broken", flush=True)
              print("[]", flush=True)
              send({"jsonrpc":"2.0","method":"unknown/notify","params":{}})
              send({"jsonrpc":"2.0","id":99,"method":"fs/read_text_file","params":{}})
            send({"jsonrpc":"2.0","id":msg["id"],"result":{"stopReason":"end_turn"}})
          elif "error" in msg:
            log.write(json.dumps(msg) + "\\n")
        """
    )
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(executable: script),
        events: HarnessTestSupport.makeEvents()
      )
    }
    defer { HarnessTestSupport.closeConnection(conn) }

    _ = try HarnessTestSupport.awaitResult { try await conn.prompt("probe") }
    let after = try HarnessTestSupport.awaitResult { try await conn.prompt("after") }
    XCTAssertEqual(after, .endTurn)
    HarnessTestSupport.closeConnection(conn)

    let errors = try String(contentsOfFile: errLog, encoding: .utf8)
      .split(separator: "\n")
      .compactMap { HarnessJSONValue.parse(line: Data($0.utf8)) }
    let summary = errors.map { ($0["id"] ?? .null, $0["error"]?["code"]?.intValue) }
    XCTAssertEqual(summary.count, 3, "空行と未知通知には応答しない")
    XCTAssertEqual(summary[0].0, .null)
    XCTAssertEqual(summary[0].1, -32700)
    XCTAssertEqual(summary[1].0, .null)
    XCTAssertEqual(summary[1].1, -32600)
    XCTAssertEqual(summary[2].0, .int(99))
    XCTAssertEqual(summary[2].1, -32601)
  }

  /// `close()` が `SIGTERM` 無視の子と孫を `killGrace` 後に `SIGKILL` 回収し、`onExit` を `.requested` で 1 回発火する。
  func testCloseKillsTermIgnoringChildAndGrandchildWithRequestedCause() throws {
    let pidFile = TestScratch.caseDir.appendingPathComponent("term-ignore-grand.pid").path
    let queue = DispatchQueue(label: "test.harness.sigkill")
    let exits = LockedBox<[HarnessACPExitReason]>([])
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          arguments: ["--ignore-sigterm", "--spawn-grandchild", pidFile],
          deliveryQueue: queue,
          timing: HarnessTestSupport.shortTiming
        ),
        events: HarnessTestSupport.makeEvents(onExit: { r in exits.mutate { $0.append(r) } })
      )
    }
    let leaderPid = conn.process.pid
    let grandPid = try HarnessTestSupport.waitForPid(atPath: pidFile)
    defer {
      _ = kill(leaderPid, SIGKILL)
      _ = kill(grandPid, SIGKILL)
    }

    HarnessTestSupport.closeConnection(conn)
    HarnessTestSupport.closeConnection(conn)
    HarnessTestSupport.drainQueue(queue)

    XCTAssertTrue(HarnessTestSupport.isProcessGone(leaderPid))
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(grandPid))
    let recorded = exits.get()
    XCTAssertEqual(recorded.count, 1, "冪等 close() でも onExit は 1 回だけ発火する")
    XCTAssertEqual(recorded.first?.cause, .requested)
    XCTAssertEqual(recorded.first?.signal, SIGKILL)
  }

  /// リーダーが停止要求なしで終了しても、同一プロセスグループの残存孫プロセスを回収する。
  func testSpontaneousLeaderExitCleansUpGrandchild() throws {
    let pidFile = TestScratch.caseDir.appendingPathComponent("spontaneous-grand.pid").path
    let queue = DispatchQueue(label: "test.harness.spontaneous")
    let exitBox = LockedBox<HarnessACPExitReason?>(nil)
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(
          arguments: ["--spawn-grandchild", pidFile],
          deliveryQueue: queue,
          timing: HarnessTestSupport.shortTiming
        ),
        events: HarnessTestSupport.makeEvents(onExit: { exitBox.set($0) })
      )
    }
    let grandPid = try HarnessTestSupport.waitForPid(atPath: pidFile)
    defer { _ = kill(grandPid, SIGKILL) }

    do {
      _ = try HarnessTestSupport.awaitResult { try await conn.prompt("!crash 0") }
      XCTFail("自発終了中に prompt() が成功した")
    } catch HarnessACPError.processExited(let reason) {
      XCTAssertNil(reason.cause)
      XCTAssertEqual(reason.exitCode, 0)
    }
    pumpMain(until: { exitBox.get() != nil })
    XCTAssertTrue(HarnessTestSupport.waitForProcessExit(grandPid), "残存孫プロセスが停止・回収される")
  }

  /// `close()` 開始後かつ子プロセス生存中（`closing && !exited`）に届いた
  /// `session/request_permission` と `session/update` を配送・起動しない。
  /// 前提: 同一 `stdout` 上で後続の保留中 `prompt` 応答が `deliveryQueue` を通過した時点で
  /// 両メッセージの `handleLine` 通過と `onUpdate` 非配送は確定する。`onPermission` は
  /// 非隔離 `Task` 起動を経由するため子生存中に `holds(for:)` で見張る（配送経路変更時に要再確認）。
  func testCloseIgnoresIncomingPermissionRequest() throws {
    let queue = DispatchQueue(label: "test.harness.closeperm")
    let permCalled = LockedBox(false)
    let updateCalled = LockedBox(false)
    let promptFlag = TestScratch.caseDir.appendingPathComponent("prompt.flag").path
    let allowExitFlag = TestScratch.caseDir.appendingPathComponent("allow-exit.flag").path
    defer { _ = try? Data("1".utf8).write(to: URL(fileURLWithPath: allowExitFlag)) }
    let script = try makePermOnTermScript(promptFlag: promptFlag, allowExitFlag: allowExitFlag)
    let longKill = HarnessProcess.Timing(killGrace: 10, drainGrace: 1, exitWaitGrace: 1)
    let conn = try HarnessTestSupport.awaitResult {
      try await HarnessACPConnection.start(
        HarnessTestSupport.makeOptions(executable: script, deliveryQueue: queue, timing: longKill),
        events: HarnessTestSupport.makeEvents(
          onUpdate: { _ in updateCalled.set(true) },
          onPermission: { _ in
            permCalled.set(true)
            return .selected(optionId: "allow")
          })
      )
    }
    let promptResult = LockedBox<HarnessACPStopReason?>(nil)
    let promptTask = Task { promptResult.set(try? await conn.prompt("hold")) }
    defer { promptTask.cancel() }
    pumpMain(until: { FileManager.default.fileExists(atPath: promptFlag) }, "prompt 到達")

    let closeDone = LockedBox(false)
    let closeTask = Task {
      await conn.close()
      closeDone.set(true)
    }
    defer { closeTask.cancel() }
    pumpMain(until: { promptResult.get() == .endTurn }, "SIGTERM 後の barrier prompt 応答が返る")
    XCTAssertFalse(closeDone.get(), "前提: 子は allowExitFlag まで生存（closing && !exited）")
    XCTAssertFalse(updateCalled.get(), "close() 開始後の session/update は配送されない")
    XCTAssertTrue(
      holds(for: 0.15) { !permCalled.get() },
      "close() 開始後の request_permission は onPermission を起動しない")
    try Data("1".utf8).write(to: URL(fileURLWithPath: allowExitFlag))
    pumpMain(until: { closeDone.get() }, "allowExitFlag 後に close() が完了する")
  }

  private func makePermOnTermScript(promptFlag: String, allowExitFlag: String) throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "perm_on_term.py",
      body: """
        import json, os, signal, sys, time
        \(HarnessTestSupport.signalSafeStdinReader)
        prompt_id = [None]
        def on_term(_sig, _frame):
          lines = [
            json.dumps({"jsonrpc":"2.0","id":"late","method":"session/request_permission",
              "params":{"sessionId":"s1","toolCall":{"toolCallId":"t9","title":"late"},"options":[]}}),
            json.dumps({"jsonrpc":"2.0","method":"session/update",
              "params":{"sessionId":"s1","update":{"sessionUpdate":"agent_message_chunk",
                "content":{"type":"text","text":"dropped"}}}}),
          ]
          if prompt_id[0] is not None:
            lines.append(json.dumps({"jsonrpc":"2.0","id":prompt_id[0],"result":{"stopReason":"end_turn"}}))
          os.write(1, ("\\n".join(lines) + "\\n").encode("utf-8"))
          while not os.path.exists(\(pythonLiteral(allowExitFlag))):
            time.sleep(0.01)
          os._exit(0)
        signal.signal(signal.SIGTERM, on_term)
        for line in iter_stdin_lines():
          msg = json.loads(line)
          m = msg.get("method")
          if m == "initialize":
            print(json.dumps({"jsonrpc":"2.0","id":msg["id"],"result":{"protocolVersion":1,
              "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}}), flush=True)
          elif m == "session/new":
            print(json.dumps({"jsonrpc":"2.0","id":msg["id"],"result":{"sessionId":"s1"}}), flush=True)
          elif m == "session/prompt":
            prompt_id[0] = msg["id"]
            tmp = \(pythonLiteral(promptFlag)) + ".tmp"
            with open(tmp, "w") as f: f.write("1")
            os.replace(tmp, \(pythonLiteral(promptFlag)))
        """
    )
  }
}
