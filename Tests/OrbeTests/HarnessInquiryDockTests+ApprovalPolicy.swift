import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 許可確認ドックからの「この会話は Allow all で続ける」昇格アクションにおける
/// 350ms 誤クリック保護・切替中のクリック／重複昇格／単一関門キーボード一元抑止・
/// 非同期失敗時の ID 錨（ライブ中別問い合わせ切替）＆ライブ照合エラー帰属・
/// 選択肢 0 件／質問型／`.never` 会話での非昇格を守る。
extension HarnessInquiryDockTests {
  /// 350ms 保護時間内の抑止、昇格実行中のクリック単発許可・重複昇格・単一関門キーボード操作の一元抑止、
  /// および昇格完了による保留許可一括解消を実 `HarnessHub` 経由で検証する。
  func testElevateToNoConfirmationGuardBusySuppressionAndResolution() throws {
    let enteredPath = TestScratch.caseDir.appendingPathComponent("dock-mode-entered.flag").path
    let releasePath = TestScratch.caseDir.appendingPathComponent("dock-mode-release.flag").path
    let answerLog = TestScratch.caseDir.appendingPathComponent("dock-perm-answers.log").path
    let rpcCountPath = TestScratch.caseDir.appendingPathComponent("dock-mode-rpc.log").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "dock_elevate_gate.py",
      body: Self.gatedElevatePython(
        enteredPath: enteredPath, releasePath: releasePath, answerLogPath: answerLog,
        rpcCountPath: rpcCountPath))

    let fixture = try openElevateDockFixture(script: script, language: .ja)
    let (hub, body, stream) = (fixture.hub, fixture.body, fixture.stream)
    defer {
      try? Data("go".utf8).write(to: URL(fileURLWithPath: releasePath))
      body.detachForClose()
      Support.shutdown(hub)
    }

    let dock = stream.inquiryDock
    var uptime: TimeInterval = 500
    dock.monotonicNow = { uptime }

    hub.submitHuman("start-perm")
    pumpMain(until: { dock.activeInquiry?.isPermission == true }, timeout: Support.timeout)
    let inquiry = try XCTUnwrap(dock.activeInquiry)

    // 1. 出現直後 350ms 未満のクリックは昇格を抑止する。
    uptime += 0.2
    dock.elevateToNoConfirmationFromClick(inquiryId: inquiry.id)
    XCTAssertFalse(dock.isElevatingApprovalPolicy, "350ms 保護時間内は昇格を開始しない")

    // 2. 350ms 経過後に昇格開始 → 切替中は重複昇格・クリック単発許可・単一関門キーボードを一元抑止。
    uptime += 0.3
    dock.elevateToNoConfirmationFromClick(inquiryId: inquiry.id)
    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: enteredPath) && dock.isApprovalPolicyBusy
      },
      timeout: Support.timeout, "承認ポリシー切替 RPC に入り isApprovalPolicyBusy が立つ")

    dock.elevateToNoConfirmationFromClick(inquiryId: inquiry.id)
    dock.submitPermissionFromClick(inquiryId: inquiry.id, optionId: "opt_reject")
    dock.handleDockKey(.digit(1), isRepeat: false)
    dock.handleDockKey(.confirm, isRepeat: false)
    dock.handleDockEscape()
    XCTAssertEqual(
      dock.permissionDraft(for: inquiry.id).selectedButtonIndex, 0,
      "切替中はキーボード選択移動も抑止され初期選択のまま変わらない")
    XCTAssertEqual(hub.inquiries.count, 1, "切替中は単発許可・拒否・Esc 拒否が送信されない")

    // 3. ゲート解放で昇格完了し、重複昇格による余分な RPC や拒否履歴なしで一括解消される。
    try Data("go".utf8).write(to: URL(fileURLWithPath: releasePath))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(hub.approvalPolicy, .never)
    XCTAssertEqual(stream.approvalPolicy, .never)
    XCTAssertTrue(hub.inquiries.isEmpty)
    XCTAssertEqual(
      try String(contentsOfFile: rpcCountPath, encoding: .utf8).split(separator: "\n").count, 1,
      "昇格実行中の重複クリックで 2 回目の set_config_option RPC を送信しない")
    XCTAssertFalse(
      hub.entries(forSession: "s1").contains {
        if case .approvalPolicy(let e) = $0 { return e.result == .rejected }
        return false
      }, "重複昇格抑止により不要な .rejected 履歴を残さない")
    XCTAssertEqual(
      try String(contentsOfFile: answerLog, encoding: .utf8).trimmingCharacters(
        in: .whitespacesAndNewlines),
      "opt_allow_once", "単発拒否は抑止され、昇格一括解消の allow_once が応答される")
  }

  /// 昇格失敗時のエラーは対象問い合わせがアクティブかつライブのときのみ無害化して反映し、
  /// ライブ中の別問い合わせ切替後・非ライブ化後は `errorMessage` を汚染しない。
  /// 選択肢 0 件・質問型・`.never` では昇格しない。
  func testElevateFailureAnchorAttributionAndNonEligibleGuards() throws {
    try verifyElevateFailureAnchorAttribution()
    try verifyNonEligibleInquiriesDoNotElevate()
  }

  // MARK: - Helpers

  private struct ElevateDockFixture {
    let hub: HarnessHub
    let body: HarnessTabBody
    let stream: HarnessStreamModel
  }

  private func openElevateDockFixture(
    script: String,
    language: Language
  ) throws -> ElevateDockFixture {
    let registry = HarnessHubRegistry()
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          cwd: TestScratch.caseDir.path, approvalPolicy: .ask,
          launcher: { _ in HarnessAdapterCommand(executable: script) }))
    }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)),
      cwd: hub.cwd, hostView: HarnessTabHostView(), binding: .fresh())
    let stream = HarnessStreamModel(body: body, localization: LocalizationStore(language: language))
    body.onChange = { [weak stream] change in
      MainActor.assumeIsolated { stream?.handleBodyChange(change) }
    }
    body.attachHub(hub)
    return ElevateDockFixture(hub: hub, body: body, stream: stream)
  }

  private func verifyElevateFailureAnchorAttribution() throws {
    let enteredPath = TestScratch.caseDir.appendingPathComponent("reject-entered.flag").path
    let releasePath = TestScratch.caseDir.appendingPathComponent("reject-release.flag").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "dock_elevate_reject.py",
      body: Self.gatedElevatePython(
        enteredPath: enteredPath, releasePath: releasePath, answerLogPath: nil,
        rejectMessage: "policy\u{202E}denied"))

    let fixture = try openElevateDockFixture(script: script, language: .en)
    let (hub, body, stream) = (fixture.hub, fixture.body, fixture.stream)
    defer {
      try? Data("go".utf8).write(to: URL(fileURLWithPath: releasePath))
      body.detachForClose()
      Support.shutdown(hub)
    }

    let dock = stream.inquiryDock
    var uptime: TimeInterval = 500
    dock.monotonicNow = { uptime }
    hub.submitHuman("start-two-perms")
    pumpMain(until: { hub.inquiries.count == 2 }, timeout: Support.timeout)
    let firstId = try XCTUnwrap(dock.activeInquiry?.id)

    // 1. 依然アクティブかつライブのまま拒否されると、無害化された拒否理由が errorMessage に入る。
    uptime += 1.0
    try Data("go".utf8).write(to: URL(fileURLWithPath: releasePath))
    dock.elevateToNoConfirmationFromClick(inquiryId: firstId)
    pumpMain(until: { dock.errorMessage != nil && !dock.isElevatingApprovalPolicy })
    let err = try XCTUnwrap(dock.errorMessage)
    XCTAssertTrue(err.contains("policydenied"), "Bidi 無害化済みの拒否理由がドックへ反映される: \(err)")
    XCTAssertFalse(err.contains("\u{202E}"))

    // 2. 昇格待機中にライブのまま別問い合わせへ切り替えると、遅れて返った失敗は帰属しない（ID 錨）。
    try FileManager.default.removeItem(atPath: releasePath)
    try? FileManager.default.removeItem(atPath: enteredPath)
    dock.setErrorMessage(nil)
    dock.elevateToNoConfirmationFromClick(inquiryId: firstId)
    pumpMain(
      until: { FileManager.default.fileExists(atPath: enteredPath) }, timeout: Support.timeout)
    dock.cycleInquiry(delta: 1)
    XCTAssertTrue(stream.isLive)
    XCTAssertNotEqual(dock.activeInquiry?.id, firstId, "ライブのまま別問い合わせへ切り替わっている")
    try Data("go".utf8).write(to: URL(fileURLWithPath: releasePath))
    pumpMain(until: { !dock.isElevatingApprovalPolicy }, timeout: Support.timeout)
    XCTAssertNil(dock.errorMessage, "ライブ中に別問い合わせへ切替後の失敗は errorMessage へ帰属しない")

    // 3. 昇格待機中に非ライブ化すると、遅れて返った拒否結果で errorMessage を書き換えない。
    let secondId = try XCTUnwrap(dock.activeInquiry?.id)
    try FileManager.default.removeItem(atPath: releasePath)
    try? FileManager.default.removeItem(atPath: enteredPath)
    uptime += 1.0
    dock.elevateToNoConfirmationFromClick(inquiryId: secondId)
    pumpMain(
      until: { FileManager.default.fileExists(atPath: enteredPath) }, timeout: Support.timeout)
    body.binding = .failed("disconnected")
    try Data("go".utf8).write(to: URL(fileURLWithPath: releasePath))
    pumpMain(until: { !dock.isElevatingApprovalPolicy }, timeout: Support.timeout)
    XCTAssertNil(dock.errorMessage, "非ライブ化後に届いた失敗で errorMessage を汚染しない")
  }

  private func verifyNonEligibleInquiriesDoNotElevate() throws {
    let emptyPerm = HarnessInquiry(
      id: "p-empty", sessionId: "s1",
      kind: .permission(
        .init(
          toolCallId: "t1", title: "empty", kind: nil, options: [], content: [],
          contentTruncated: false, rawInput: nil, rawInputTruncated: false)))
    let question = HarnessInquiry(
      id: "q-1", sessionId: "s1",
      kind: .question(questions: [
        .init(
          question: "Q?", header: "H", options: [.init(label: "A", description: "")],
          multiSelect: false)
      ]))
    let validPerm = HarnessInquiry(
      id: "p-valid", sessionId: "s1",
      kind: .permission(
        .init(
          toolCallId: "t2", title: "run", kind: nil,
          options: [.init(optionId: "allow", name: "Allow", kind: .allowOnce)],
          content: [], contentTruncated: false, rawInput: nil, rawInputTruncated: false)))

    let afterGuard = ProcessInfo.processInfo.systemUptime + 1.0
    for (inquiry, policy, label) in [
      (emptyPerm, HarnessApprovalPolicy.ask, "選択肢 0 件許可"),
      (question, HarnessApprovalPolicy.ask, "質問型"),
      (validPerm, HarnessApprovalPolicy.never, "既に .never"),
    ] {
      let stream = HarnessStreamModel.preview(
        screenMode: .stream(banner: nil), inquiries: [inquiry], approvalPolicy: policy)
      let dock = stream.inquiryDock
      dock.monotonicNow = { afterGuard }
      dock.elevateToNoConfirmationFromClick(inquiryId: inquiry.id)
      XCTAssertFalse(dock.isElevatingApprovalPolicy, "\(label) では昇格を開始しない")
    }

    // 対照: 選択肢あり許可・.ask のライブ preview では昇格が開始される（否定条件の対）。
    let eligibleStream = HarnessStreamModel.preview(
      screenMode: .stream(banner: nil), inquiries: [validPerm], approvalPolicy: .ask)
    let eligibleDock = eligibleStream.inquiryDock
    eligibleDock.monotonicNow = { afterGuard }
    eligibleDock.elevateToNoConfirmationFromClick(inquiryId: validPerm.id)
    XCTAssertTrue(
      eligibleDock.isElevatingApprovalPolicy,
      "対照: 選択肢あり許可・.ask なら同期的に昇格開始する（これが成り立たねば上の非昇格検証も無効）")
    pumpMain(until: { !eligibleDock.isElevatingApprovalPolicy })
  }

  private static func gatedElevatePython(
    enteredPath: String,
    releasePath: String,
    answerLogPath: String?,
    rpcCountPath: String? = nil,
    rejectMessage: String? = nil
  ) -> String {
    let logExpr = answerLogPath.map { HarnessEngineTests.jsonLiteral($0) } ?? "None"
    let rpcExpr = rpcCountPath.map { HarnessEngineTests.jsonLiteral($0) } ?? "None"
    let rejExpr = rejectMessage.map { HarnessEngineTests.jsonLiteral($0) } ?? "None"
    return """
      import json, os, sys, threading, time
      entered = \(HarnessEngineTests.jsonLiteral(enteredPath))
      release = \(HarnessEngineTests.jsonLiteral(releasePath))
      log_path = \(logExpr)
      rpc_path = \(rpcExpr)
      reject_msg = \(rejExpr)
      pending_prompt_id = None
      lock = threading.Lock()
      def send(obj):
        with lock: print(json.dumps(obj), flush=True)
      def mode_opt(cur):
        return {"id":"mode","name":"Mode","category":"mode","type":"select","currentValue":cur,
                "options":[{"value":"default","name":"default"},{"value":"auto","name":"auto"},
                           {"value":"bypassPermissions","name":"bypassPermissions"}]}
      def handle_set(req_id, val):
        if rpc_path:
          with lock:
            with open(rpc_path, "a") as f: f.write(val + "\\n")
        with open(entered + ".tmp", "w") as f: f.write("in")
        os.replace(entered + ".tmp", entered)
        while not os.path.exists(release):
          time.sleep(0.005)
        if reject_msg is not None:
          send({"jsonrpc":"2.0","id":req_id,"error":{"code":-32001,"message":reject_msg}})
        else:
          send({"jsonrpc":"2.0","id":req_id,"result":{"configOptions":[mode_opt(val)]}})
      def send_perm(pid, tcid, title):
        send({"jsonrpc":"2.0","id":pid,"method":"session/request_permission",
          "params":{"sessionId":"s1","toolCall":{"toolCallId":tcid,"title":title},
            "options":[{"optionId":"opt_reject","name":"Reject","kind":"reject_once"},
                       {"optionId":"opt_allow_once","name":"Allow","kind":"allow_once"}]}})
      for line in sys.stdin:
        msg = json.loads(line)
        m, mid = msg.get("method"), msg.get("id")
        if m == "initialize":
          send({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
            "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}})
        elif m == "session/new":
          send({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1",
            "configOptions":[mode_opt("default")]}})
        elif m == "session/prompt":
          pending_prompt_id = mid
          text = "".join(b.get("text", "") for b in msg["params"].get("prompt", []))
          send_perm("perm-1", "tc-1", "run-cmd")
          if "start-two-perms" in text:
            send_perm("perm-2", "tc-2", "run-cmd-2")
        elif m == "session/set_config_option":
          threading.Thread(target=handle_set, args=(mid, msg["params"]["value"]), daemon=True).start()
        elif mid == "perm-1" and "result" in msg:
          if log_path:
            out = msg["result"].get("outcome", {})
            with open(log_path, "a") as f: f.write((out.get("optionId") or out.get("outcome","")) + "\\n")
          if pending_prompt_id is not None:
            send({"jsonrpc":"2.0","id":pending_prompt_id,"result":{"stopReason":"end_turn"}})
            pending_prompt_id = None
      """
  }
}
