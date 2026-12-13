import Darwin
import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `HarnessHub` の u9 追加契約——`setModel(_:)` 開始時の `isModelSwitching == true` 通知と
/// 成功・拒否・切断時の解除先行順序、`modelSwitchBlocker` 4 分類、中断専用述語 `hasRunningTurn`
/// （非ターン質問待ち・静止膠着を除外）、待機中限定 `queuedHumanInputs`（アイドル送信非明滅）を守る。
///
/// 壊れると何が起きるか。ステータス行とモデルパレットが「切替中…」のまま永久ロックされる。
/// 確認ドックや静止膠着中にキーボード中断が誤爆する。アイドル時の通常送信ごとに送信待ち帯が
/// 1 フレーム明滅して入力欄が上下に揺れる。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// `setModel(_:)` は開始通知で `isModelSwitching == true` と `.switching` を出し、
  /// 成功・RPC 拒否・切替中プロセス終了のいずれでも最終 `.sessionsChanged` 時点で
  /// `isModelSwitching == false` が確定している。切替中の待機入力は完了後に自動実行される。
  func testSetModelEmitsSwitchingTrueAndClearsBeforeFinalSessionsChangedAcrossOutcomes() throws {
    try verifySetModelSuccessAndRejectNotificationOrder()
    try verifySetModelClearsSwitchingOnDisconnect()
  }

  /// `modelSwitchBlocker` の状態分類、`hasRunningTurn`（非ターン質問待ち・膠着を除外）、
  /// `queuedHumanInputs`（アイドル送信は非表示、稼働中のみ `.human`/`.skill` の `shown` を返す）を守る。
  func testModelSwitchBlockerHasRunningTurnAndQueuedHumanInputsContracts() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    provider.skills["greet"] = .init(
      name: "greet", directory: "/skills/greet", body: "!say expanded-body")

    let hub = try HarnessHub.makeNew(Support.makeOptions(contextProvider: provider))
    defer { Support.shutdown(hub) }

    // 1. 未接続（makeNew 直後）
    XCTAssertEqual(hub.modelSwitchBlocker, .notReady)
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertEqual(hub.queuedHumanInputs, [])

    try Support.awaitMain { try await hub.startRootSession() }
    XCTAssertNil(hub.modelSwitchBlocker)
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertEqual(hub.queuedHumanInputs, [])

    // 2. アイドル通常送信の同期直後: queuedHumanInputs は明滅しない（対: hasRunningTurn / .turnActive は同期に立つ）。
    hub.submitHuman("!say quick-turn")
    XCTAssertEqual(hub.queuedHumanInputs, [], "アイドル通常送信の同期直後は送信待ち帯を出さない")
    XCTAssertTrue(hub.hasRunningTurn, "投入同期直後は hasStartingInbox により稼働中扱い")
    XCTAssertEqual(hub.modelSwitchBlocker, .turnActive)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout, "通常ターン完了で非稼働へ戻る")
    XCTAssertNil(hub.modelSwitchBlocker)

    try verifyQueuedInputsDuringActiveTurn(hub: hub)
    try verifyNonTurnWaitingAndDeadlockExcludeHasRunningTurn(hub: hub)

    // 5. 閉鎖後
    hub.prepareShutdown()
    XCTAssertEqual(hub.modelSwitchBlocker, .closing)
    XCTAssertFalse(hub.hasRunningTurn)
    XCTAssertEqual(hub.queuedHumanInputs, [])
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
    let pidPath = dir.appendingPathComponent("sm-u9-1.pid").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "u9_set_model_seq.py",
      body: Self.setModelSequencePython(
        pidPath: pidPath, steps: [(req1, dec1), (req2, dec2)]))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(launcher: { _ in HarnessAdapterCommand(executable: script) }))
    }
    let pid = try HarnessTestSupport.waitForPid(atPath: pidPath)
    defer { _ = kill(pid, SIGKILL) }
    defer { Support.shutdown(hub) }
    defer {
      _ = try? Data("ok".utf8).write(to: URL(fileURLWithPath: dec1))
      _ = try? Data("err".utf8).write(to: URL(fileURLWithPath: dec2))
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

    // 成功経路・RPC 拒否経路の順に通知順序を検証する。
    try verifySetModelSuccessStep(
      hub: hub, reqPath: req1, decPath: dec1,
      readObserved: { observed }, clearObserved: { observed.removeAll() })
    try verifySetModelRejectStep(
      hub: hub, reqPath: req2, decPath: dec2,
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
    let task1 = Task { @MainActor in successResult = await hub.setModel("fake-large") }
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
    try Data("ok".utf8).write(to: URL(fileURLWithPath: decPath))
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
    let task2 = Task { @MainActor in rejectResult = await hub.setModel("fake-small") }
    defer { task2.cancel() }
    pumpMain(until: { FileManager.default.fileExists(atPath: reqPath) }, timeout: Support.timeout)
    XCTAssertTrue(readObserved().contains { $0.isModelSwitching })

    clearObserved()
    try Data("err".utf8).write(to: URL(fileURLWithPath: decPath))
    pumpMain(until: { rejectResult != nil }, timeout: Support.timeout)
    guard case .rejected = try XCTUnwrap(rejectResult) else {
      return XCTFail("RPC 失敗は rejected を返す")
    }
    let afterReject = try XCTUnwrap(readObserved().last)
    XCTAssertFalse(afterReject.isModelSwitching, "拒否時の sessionsChanged 時点で解除済み")
    XCTAssertNil(afterReject.blocker, "拒否後は blocker が nil へ戻る")
    XCTAssertFalse(hub.isModelSwitching)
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
    defer { _ = try? Data("exit".utf8).write(to: URL(fileURLWithPath: dec)) }

    var result: HarnessSetModelResult?
    let task = Task { @MainActor in result = await hub.setModel("fake-large") }
    defer { task.cancel() }
    pumpMain(until: { FileManager.default.fileExists(atPath: req) }, timeout: Support.timeout)
    XCTAssertTrue(hub.isModelSwitching)

    // 切替途中で子プロセスが終了し、接続不一致／終了経路に入っても isModelSwitching が残留しない。
    try Data("exit".utf8).write(to: URL(fileURLWithPath: dec))
    pumpMain(until: { result != nil }, timeout: Support.timeout)
    guard case .rejected = try XCTUnwrap(result) else {
      return XCTFail("切断時は rejected を返す")
    }
    XCTAssertFalse(hub.isModelSwitching, "切替中の切断後も isModelSwitching が永久残留しない")
  }

  private func verifyQueuedInputsDuringActiveTurn(hub: HarnessHub) throws {
    let outcomesBefore = Support.outcomeCount(in: hub)
    hub.submitHuman("!permission gate-u9-queue")
    let gate = try Support.waitForPermission(in: hub, title: "gate-u9-queue", sessionId: "s1")
    XCTAssertTrue(hub.hasRunningTurn)
    XCTAssertEqual(hub.modelSwitchBlocker, .turnActive)

    hub.submitHuman("!say queued-plain")
    hub.submitHuman("/greet param1")
    XCTAssertEqual(
      hub.queuedHumanInputs, ["!say queued-plain", "/greet param1"],
      "稼働中ターンのみ .human / .skill の表示原文 shown を順序どおり返す")

    try hub.answer(inquiryId: gate.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: hub, atLeast: outcomesBefore + 2)
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout)
    XCTAssertEqual(hub.queuedHumanInputs, [])
  }

  private func verifyNonTurnWaitingAndDeadlockExcludeHasRunningTurn(hub: HarnessHub) throws {
    // 非ターン質問待ち（AskUserQuestion 完了後の .waitingUser）: hasActiveOrWaitingWork は true だが hasRunningTurn は false。
    let askUser = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "どちらですか", "header": "選択",
            "options": [["label": "A", "description": "案A"]], "multiSelect": false,
          ]
        ]
      ])
    hub.submitHuman(askUser)
    pumpMain(
      until: { hub.inquiries.count == 1 && hub.sessionSnapshot(id: "s1")?.state == .waitingUser },
      timeout: Support.timeout, "質問待ち到達")
    XCTAssertTrue(hub.hasActiveOrWaitingWork)
    XCTAssertFalse(hub.hasRunningTurn, "非ターン質問待ちではキーボード中断条件 hasRunningTurn == false")

    let outcomesBeforeAnswer = Support.outcomeCount(in: hub)
    try hub.answer(
      inquiryId: try XCTUnwrap(hub.currentInquiry?.id), with: .question(answers: ["A"]))
    Support.waitForOutcomes(in: hub, atLeast: outcomesBeforeAnswer + 1)
    pumpMain(until: { !hub.hasRunningTurn }, timeout: Support.timeout)

    // 静止した親待ち膠着: deadlockedChildIds 非空・hasActiveOrWaitingWork == true でも hasRunningTurn == false。
    let s1Outcomes = Support.outcomeCount(in: hub, sessionId: "s1")
    let askParent = try Support.toolLine("AskParent", ["question": "help"])
    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": askParent]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= s1Outcomes + 2
          && Support.outcomeCount(in: hub, sessionId: "s2") >= 1
          && !hub.deadlockedChildIds.isEmpty
      },
      timeout: Support.timeout, "親待ち膠着に到達")
    XCTAssertTrue(hub.hasActiveOrWaitingWork)
    XCTAssertFalse(hub.hasRunningTurn, "静止した膠着中はキーボード中断条件 hasRunningTurn == false")
  }

  private static func setModelSequencePython(
    pidPath: String,
    steps: [(req: String, dec: String)]
  ) -> String {
    let encodedSteps = steps.map { "(\(jsonLiteral($0.req)), \(jsonLiteral($0.dec)))" }
      .joined(separator: ", ")
    return """
      import json, os, sys, time
      with open(\(jsonLiteral(pidPath)), "w") as f: f.write(str(os.getpid()))
      steps, step_idx, current_model = [\(encodedSteps)], 0, "fake-small"
      def send(obj): print(json.dumps(obj), flush=True)
      def atomic_write(path, text):
        tmp = path + ".tmp"
        with open(tmp, "w") as f: f.write(text)
        os.replace(tmp, path)
      def config_options():
        return [{"id": "model", "name": "Model", "category": "model", "type": "select",
          "currentValue": current_model,
          "options": [{"value": "fake-small", "name": "Fake Small"},
                      {"value": "fake-large", "name": "Fake Large"}]}]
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
            send({"jsonrpc":"2.0","id":mid,"error":{"code":-32000,"message":"switch rejected"}})
          else:
            current_model = msg["params"]["value"]
            send({"jsonrpc":"2.0","id":mid,"result":{"configOptions":config_options()}})
        elif m == "session/prompt":
          send({"jsonrpc":"2.0","id":mid,"result":{"stopReason":"end_turn"}})
      """
  }
}
