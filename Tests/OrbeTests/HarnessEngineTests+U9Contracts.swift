import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessHub` の u9 モデル切替契約——`setModel(_:)` 開始時の `isModelSwitching == true` 通知と
/// 成功・RPC 拒否（失敗理由無害化）・明示終了・切替中異常終了での解除先行順序と
/// 偽の `.model(.rejected)` 非記録を守る。
///
/// 壊れると何が起きるか。ツールバーとモデルパレットが「切替中…」のまま永久ロックされる、
/// 切替中クラッシュで偽の拒否履歴が DB へ残る、外部 ACP の生 ANSI/Bidi 失敗理由が履歴・UI へ流入する。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// `setModel(_:)` は開始通知で `isModelSwitching == true` と `.switching` を出し、
  /// 成功・RPC 拒否・明示終了・切替中プロセス異常終了のいずれでも最終 `.sessionsChanged` 時点で
  /// `isModelSwitching == false` が確定している。切替中の待機入力は完了後に自動実行される。
  func testSetModelEmitsSwitchingTrueAndClearsBeforeFinalSessionsChangedAcrossOutcomes() throws {
    try verifySetModelSuccessAndRejectNotificationOrder()
    try verifySetModelClearsSwitchingOnDisconnect()
    try verifySetModelProcessExitedBeforeOnExitDoesNotRecordRejected()
  }

  // MARK: - Helpers

  private struct SessionNotificationSnapshot: Equatable {
    let isModelSwitching: Bool
    let blocker: HarnessModelSwitchBlocker?
    let model: String?
  }

  private func verifySetModelSuccessAndRejectNotificationOrder() throws {
    let dir = TestScratch.caseDir
    let req1 = dir.appendingPathComponent("sm-u9-req-1.flag").path
    let dec1 = dir.appendingPathComponent("sm-u9-dec-1.txt").path
    let req2 = dir.appendingPathComponent("sm-u9-req-2.flag").path
    let dec2 = dir.appendingPathComponent("sm-u9-dec-2.txt").path
    let req3 = dir.appendingPathComponent("sm-u9-req-3.flag").path
    let dec3 = dir.appendingPathComponent("sm-u9-dec-3.txt").path
    let pidPath = dir.appendingPathComponent("sm-u9-1.pid").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "u9_set_model_seq.py",
      body: Self.setModelSequencePython(
        pidPath: pidPath, steps: [(req1, dec1), (req2, dec2), (req3, dec3)]))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(launcher: { _ in HarnessAdapterCommand(executable: script) }))
    }
    let pid = try HarnessTestSupport.waitForPid(atPath: pidPath)
    defer { _ = kill(pid, SIGKILL) }
    defer { Support.shutdown(hub) }
    defer {
      Self.writeDecision("ok", to: dec1)
      Self.writeDecision("err", to: dec2)
      Self.writeDecision("ok", to: dec3)
    }

    var observed: [SessionNotificationSnapshot] = []
    _ = hub.addObserver { [weak hub] event in
      guard event == .sessionsChanged, let hub else { return }
      observed.append(
        SessionNotificationSnapshot(
          isModelSwitching: hub.isModelSwitching,
          blocker: hub.modelSwitchBlocker,
          model: hub.sessionSnapshot(id: "s1")?.model
        ))
    }

    // 成功・RPC 拒否（理由無害化含む）・切替中 prepareShutdown の通知順序を検証する。
    try verifySetModelSuccessStep(
      hub: hub, reqPath: req1, decPath: dec1,
      readObserved: { observed }, clearObserved: { observed.removeAll() })
    try verifySetModelRejectStep(
      hub: hub, reqPath: req2, decPath: dec2,
      readObserved: { observed }, clearObserved: { observed.removeAll() })
    try verifySetModelShutdownStep(
      hub: hub, reqPath: req3, decPath: dec3,
      readObserved: { observed }, clearObserved: { observed.removeAll() })
  }

  private func verifySetModelSuccessStep(
    hub: HarnessHub,
    reqPath: String,
    decPath: String,
    readObserved: () -> [SessionNotificationSnapshot],
    clearObserved: () -> Void
  ) throws {
    var successResult: HarnessSetModelResult?
    let task1 = Task { @MainActor in
      successResult = await hub.setModel("fake-large", origin: .manual)
    }
    defer { task1.cancel() }
    pumpMain(until: { FileManager.default.fileExists(atPath: reqPath) }, timeout: Support.timeout)
    XCTAssertTrue(hub.isModelSwitching)
    XCTAssertEqual(hub.modelSwitchBlocker, .switching)
    XCTAssertTrue(
      readObserved().contains { $0.isModelSwitching && $0.blocker == .switching },
      "開始時の sessionsChanged 通知で isModelSwitching == true を受け取れる")

    hub.submitHuman("queued-during-switch")
    XCTAssertEqual(hub.queuedHumanInputs, ["queued-during-switch"], "切替中の入力は送信待ちへ載る")

    clearObserved()
    try Self.writeDecisionStrict("ok", to: decPath)
    pumpMain(until: { successResult == .switched("fake-large") }, timeout: Support.timeout)
    let afterSuccess = try XCTUnwrap(readObserved().first)
    XCTAssertFalse(afterSuccess.isModelSwitching, "成功時の sessionsChanged 時点で解除済み")
    XCTAssertEqual(afterSuccess.model, "fake-large")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout)
  }

  private func verifySetModelRejectStep(
    hub: HarnessHub,
    reqPath: String,
    decPath: String,
    readObserved: () -> [SessionNotificationSnapshot],
    clearObserved: () -> Void
  ) throws {
    clearObserved()
    var rejectResult: HarnessSetModelResult?
    let task2 = Task { @MainActor in
      rejectResult = await hub.setModel("fake-small", origin: .manual)
    }
    defer { task2.cancel() }
    pumpMain(until: { FileManager.default.fileExists(atPath: reqPath) }, timeout: Support.timeout)
    XCTAssertTrue(readObserved().contains { $0.isModelSwitching })

    clearObserved()
    try Self.writeDecisionStrict("err", to: decPath)
    pumpMain(until: { rejectResult != nil }, timeout: Support.timeout)
    guard case .rejected(let reason) = try XCTUnwrap(rejectResult) else {
      return XCTFail("RPC 失敗は rejected を返す")
    }
    XCTAssertFalse(reason.contains("\u{001B}"), "ACP 失敗理由の ANSI エスケープは無害化する")
    XCTAssertFalse(reason.contains("\u{202E}"), "ACP 失敗理由の Bidi 制御文字は無害化する")
    XCTAssertFalse(reason.contains("\n"), "ACP 失敗理由の改行は単一行化する")
    XCTAssertFalse(reason.contains("\u{0007}"), "ACP 失敗理由の制御文字は無害化する")
    XCTAssertTrue(reason.contains("switch") && reason.contains("rejected"))
    let rejectedEntry = hub.entries(forSession: "s1").compactMap { entry -> HarnessModelEntry? in
      if case .model(let model) = entry, model.result == .rejected { model } else { nil }
    }.last
    XCTAssertEqual(rejectedEntry?.error, reason, "確定履歴にも無害化済み理由を記録する")

    let afterReject = try XCTUnwrap(readObserved().last)
    XCTAssertFalse(afterReject.isModelSwitching, "拒否時の sessionsChanged 時点で解除済み")
    XCTAssertNil(afterReject.blocker, "拒否後は blocker が nil へ戻る")
    XCTAssertFalse(hub.isModelSwitching)
  }

  private func verifySetModelShutdownStep(
    hub: HarnessHub,
    reqPath: String,
    decPath: String,
    readObserved: () -> [SessionNotificationSnapshot],
    clearObserved: () -> Void
  ) throws {
    clearObserved()
    var result: HarnessSetModelResult?
    let task = Task { @MainActor in result = await hub.setModel("fake-small", origin: .manual) }
    defer { task.cancel() }
    pumpMain(until: { FileManager.default.fileExists(atPath: reqPath) }, timeout: Support.timeout)
    XCTAssertTrue(hub.isModelSwitching)
    let modelEntriesBefore = hub.entries(forSession: "s1").filter {
      if case .model = $0 { true } else { false }
    }.count

    clearObserved()
    hub.prepareShutdown()
    let shutdownSnap = try XCTUnwrap(readObserved().last)
    XCTAssertFalse(shutdownSnap.isModelSwitching, "prepareShutdown の最終通知で切替中は false")
    XCTAssertEqual(shutdownSnap.blocker, .closing)

    try Self.writeDecisionStrict("ok", to: decPath)
    pumpMain(until: { result != nil }, timeout: Support.timeout)
    XCTAssertEqual(result, .rejected("会話は終了しています。"))
    let modelEntriesAfter = hub.entries(forSession: "s1").filter {
      if case .model = $0 { true } else { false }
    }.count
    XCTAssertEqual(modelEntriesAfter, modelEntriesBefore, "終了開始後の RPC 応答は履歴記録しない")
  }

  private func verifySetModelClearsSwitchingOnDisconnect() throws {
    let dir = TestScratch.caseDir
    let req = dir.appendingPathComponent("sm-u9-disc-req.flag").path
    let dec = dir.appendingPathComponent("sm-u9-disc-dec.txt").path
    let pidPath = dir.appendingPathComponent("sm-u9-disc.pid").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "u9_set_model_disc.py",
      body: Self.setModelSequencePython(pidPath: pidPath, steps: [(req, dec)]))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(launcher: { _ in HarnessAdapterCommand(executable: script) }))
    }
    let pid = try HarnessTestSupport.waitForPid(atPath: pidPath)
    defer { _ = kill(pid, SIGKILL) }
    defer { Support.shutdown(hub) }
    defer { Self.writeDecision("exit", to: dec) }

    var observed: [SessionNotificationSnapshot] = []
    _ = hub.addObserver { [weak hub] event in
      guard event == .sessionsChanged, let hub else { return }
      observed.append(
        SessionNotificationSnapshot(
          isModelSwitching: hub.isModelSwitching,
          blocker: hub.modelSwitchBlocker,
          model: hub.sessionSnapshot(id: "s1")?.model
        ))
    }

    var result: HarnessSetModelResult?
    let task = Task { @MainActor in result = await hub.setModel("fake-large", origin: .manual) }
    defer { task.cancel() }
    pumpMain(until: { FileManager.default.fileExists(atPath: req) }, timeout: Support.timeout)
    XCTAssertTrue(hub.isModelSwitching)
    XCTAssertTrue(observed.contains { $0.isModelSwitching && $0.blocker == .switching })

    // 切替中の親プロセス異常終了では偽の .model(.rejected) を記録せず最終通知で切替中解除・closing となる。
    observed.removeAll()
    try Self.writeDecisionStrict("exit", to: dec)
    pumpMain(until: { result != nil && hub.closing }, timeout: Support.timeout)
    XCTAssertEqual(result, .rejected("会話は終了しています。"))
    let finalSnap = try XCTUnwrap(observed.last)
    XCTAssertFalse(finalSnap.isModelSwitching, "切断後の最終 sessionsChanged で切替中解除")
    XCTAssertEqual(finalSnap.blocker, .closing)
    XCTAssertFalse(hub.isModelSwitching, "切替中の切断後も isModelSwitching が永久残留しない")
    let hasRejectedEntry = hub.entries(forSession: "s1").contains {
      if case .model(let entry) = $0, entry.result == .rejected { true } else { false }
    }
    XCTAssertFalse(hasRejectedEntry, "切替中の異常終了で偽の .model(.rejected) を記録しない")
  }

  /// `onExit` 配送より先に `finishModelSwitch` が `processExited` を受け取る競合順でも、
  /// 致命終了経路へ合流して偽の `.model(.rejected)` を履歴へ記録しない。
  private func verifySetModelProcessExitedBeforeOnExitDoesNotRecordRejected() throws {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions())
    }
    defer { Support.shutdown(hub) }

    var fatalReceived = false
    var lastSnap: SessionNotificationSnapshot?
    _ = hub.addObserver { [weak hub] event in
      guard let hub else { return }
      switch event {
      case .fatal: fatalReceived = true
      case .sessionsChanged:
        lastSnap = SessionNotificationSnapshot(
          isModelSwitching: hub.isModelSwitching,
          blocker: hub.modelSwitchBlocker,
          model: hub.sessionSnapshot(id: "s1")?.model
        )
      default: break
      }
    }

    let conn = try XCTUnwrap(hub.rootSession.connection)
    conn.ioQueue.sync {
      conn.exited = true
      conn.exitReason = HarnessACPExitReason(
        cause: nil, exitCode: 1, signal: nil, stderrTail: "")
    }

    let result = try Support.awaitMain { await hub.setModel("fake-large", origin: .manual) }
    XCTAssertEqual(result, .rejected("会話は終了しています。"))
    XCTAssertTrue(fatalReceived, "processExited 先着時は致命終了経路へ合流する")
    XCTAssertTrue(hub.closing)
    XCTAssertEqual(lastSnap?.isModelSwitching, false)
    XCTAssertEqual(lastSnap?.blocker, .closing)
    let hasRejectedEntry = hub.entries(forSession: "s1").contains {
      if case .model(let entry) = $0, entry.result == .rejected { true } else { false }
    }
    XCTAssertFalse(hasRejectedEntry, "processExited 競合時に偽の .model(.rejected) を記録しない")
  }

  private static func writeDecision(_ text: String, to path: String) {
    _ = try? Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
  }

  private static func writeDecisionStrict(_ text: String, to path: String) throws {
    try Data(text.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
  }

  private static func setModelSequencePython(
    pidPath: String,
    steps: [(req: String, dec: String)]
  ) -> String {
    let encodedSteps = steps.map { "(\(jsonLiteral($0.req)), \(jsonLiteral($0.dec)))" }
      .joined(separator: ", ")
    return """
      import json, os, sys, time
      def send(obj): print(json.dumps(obj), flush=True)
      def atomic_write(path, text):
        tmp = path + ".tmp"
        with open(tmp, "w") as f: f.write(text)
        os.replace(tmp, path)
      atomic_write(\(jsonLiteral(pidPath)), str(os.getpid()))
      steps, step_idx, current_model = [\(encodedSteps)], 0, "fake-small"
      def config_options():
        return [{"id": "model", "name": "Model", "category": "model", "type": "select",
          "currentValue": current_model,
          "options": [{"value": "fake-small", "name": "Fake Small"},
                      {"value": "fake-large", "name": "Fake Large"}]},
          \(HarnessTestSupport.defaultModeConfigOptionPython)]
      for line in sys.stdin:
        msg = json.loads(line)
        m, mid = msg.get("method"), msg.get("id")
        if m == "initialize":
          send({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
            "agentInfo":{"name":"py-u9","version":"0.1"},
            "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}})
        elif m == "session/new":
          send({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s-u9","configOptions":config_options()}})
        elif m == "session/set_config_option":
          req_flag, dec_path = steps[step_idx]; step_idx += 1
          atomic_write(req_flag, "1")
          while not os.path.exists(dec_path): time.sleep(0.01)
          decision = open(dec_path).read().strip()
          if decision == "exit": os._exit(1)
          elif decision == "err":
            send({"jsonrpc":"2.0","id":mid,"error":{"code":-32000,
              "message":"\\u001b[31m\\u202eswitch\\nrejected\\u0007\\u001b[0m"}})
          elif decision == "ok":
            current_model = msg["params"]["value"]
            send({"jsonrpc":"2.0","id":mid,"result":{"configOptions":config_options()}})
          else:
            sys.stderr.write(f"unexpected decision: {decision!r}\\n")
            os._exit(2)
        elif m == "session/prompt":
          send({"jsonrpc":"2.0","id":mid,"result":{"stopReason":"end_turn"}})
      """
  }
}
