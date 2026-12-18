import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// エンジン結合境界（自発 `cancelled` 失敗統合・再開モデルフォールバック・
/// 同期ターン閉鎖と未接続再開 `onlyIfOpen`・親 `setModel` 排他と受信箱保留・`AskParent` 膠着検出・
/// 配信フレーミング・`allowAlways` 非フォールバック・承認プレビュー・`codex` 未相関許可）を守る。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  /// Orbe の取消を伴わない自発 `stopReason: "cancelled"` は子で失敗報告＋サブツリー停止、
  /// 親で失敗確定＋未読完了点灯になる。
  func testSpontaneousCancelledStopReasonFailsChildAndRoot() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(identity: .init(name: "parent-role", source: .user), allowedRoles: ["leaf"]))
    provider.registerRole(.init(identity: .init(name: "leaf", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }

    let grandSpawn = try Support.toolLine("Agent", ["role": "leaf", "prompt": "!hang"])
    let childPrompt = "\(grandSpawn)\n!permission gate-child\n!stop cancelled"
    hub.submitHuman(try Support.toolLine("Agent", ["role": "parent-role", "prompt": childPrompt]))
    let gate = try Support.waitForPermission(in: hub, title: "gate-child", sessionId: "s2")
    pumpMain(
      until: { hub.sessionSnapshot(id: "s3")?.isConnected == true }, timeout: Support.timeout)
    try hub.answer(inquiryId: gate.id, with: .permission(optionId: "allow"))

    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && hub.sessionSnapshot(id: "s2")?.isConnected == false
          && hub.sessionSnapshot(id: "s3")?.isConnected == false
      },
      timeout: Support.timeout, "子の自発 cancelled でサブツリー停止と親への失敗報告が完了する")
    let failedDelivered = Support.deliveredItems(in: hub, sessionId: "s1")
      .flatMap { $0 }
      .filter { $0.kind == .childFailed }
    XCTAssertEqual(failedDelivered.count, 1)
    XCTAssertTrue(try XCTUnwrap(failedDelivered.first).shown.contains("cancelled"))

    hub.consumeUnreadCompletion()
    hub.submitHuman("!stop cancelled")
    Support.waitForOutcomes(in: hub, sessionId: "s1", atLeast: 3)
    XCTAssertTrue(
      hub.entries(forSession: "s1").contains {
        if case .outcome(.failed(let reason, _)) = $0 {
          reason.contains("cancelled")
        } else {
          false
        }
      }, "親の自発 cancelled も失敗確定になる")
    XCTAssertTrue(hub.hasUnreadCompletion)
  }

  /// 再開時の任意モデル上書きは親のみに適用し、子は保存モデルを維持する。
  /// 廃止・選択肢外モデルは現在の既定モデルへフォールバックして `.connected` 直後に `.fallback` を記録する。
  func testResumedModelFallbackOverridesOnlyRootAndKeepsChildModel() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))

    let id = UUID().uuidString
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id, cwd: TestScratch.caseDir.path,
          workspaceId: Support.defaultWorkspaceId, workspaceRootPath: TestScratch.caseDir.path,
          title: "resume-model", createdAt: now, updatedAt: now, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
              model: "fake-large", agentSessionId: "a1", startSeq: 0, newEntries: []),
            .init(
              id: "s2", seq: 2, kind: .claude, parentId: "s1", role: "worker", roleSource: .user,
              model: "retired-child", agentSessionId: "a2", startSeq: 0, newEntries: []),
          ])))

    let resumed = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id,
        options: Support.makeResumeOptions(model: "retired-root", contextProvider: provider))
    }
    XCTAssertEqual(resumed.sessionSnapshot(id: "s1")?.model, "fake-small")
    assertConnectedFollowedByFallback(
      entries: resumed.entries(forSession: "s1"), requested: "retired-root", actual: "fake-small")

    resumed.submitHuman(try Support.toolLine("Agent", ["resume": "s2", "prompt": "!say ok"]))
    Support.waitForOutcomes(in: resumed, sessionId: "s1", atLeast: 2)
    XCTAssertEqual(resumed.sessionSnapshot(id: "s2")?.model, "fake-small")
    assertConnectedFollowedByFallback(
      entries: resumed.entries(forSession: "s2"), requested: "retired-child", actual: "fake-small")
  }

  /// 稼働中会話の閉鎖はプロセス回収待ち前の同期ターンで 1 回だけ記録され、
  /// 未接続再開（`.starting`）の閉鎖は既閉鎖を保護しつつ未閉鎖行のみ記録する。
  func testSyncClosureBeforeReapAndUnestablishedResumeOnlyIfOpen() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    // (1) 稼働中会話: allowExit 投入前（回収待ち中）に既に DB 閉鎖済み・重複 shutdown は先勝ち。
    let termFlag = TestScratch.caseDir.appendingPathComponent("cl-term.flag").path
    let allowExit = TestScratch.caseDir.appendingPathComponent("cl-exit.flag").path
    defer { _ = try? Data("1".utf8).write(to: URL(fileURLWithPath: allowExit)) }
    let script = try Self.makeGatedTermScript(
      named: "gated_closure.py", termFlag: termFlag, allowExit: allowExit, grandchildPidFile: nil)
    let longKill = HarnessProcess.Timing(killGrace: 30, drainGrace: 5, exitWaitGrace: 5)
    let activeId = UUID().uuidString
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          conversationId: activeId,
          launcher: { _ in HarnessAdapterCommand(executable: script) },
          processTiming: longKill))
    }
    hub.submitHuman("materialize")
    Support.waitForOutcomes(in: hub, atLeast: 1)

    let firstClose = HarnessConversationClosure(closedAt: t0, origin: .gesture, title: "先勝ち")
    let secondClose = HarnessConversationClosure(
      closedAt: t0.addingTimeInterval(10), origin: .controlAPI, title: "後着無視")
    let stop1 = Task { @MainActor in
      await registry.shutdown(conversationId: activeId, closure: firstClose)
    }
    pumpMain(until: { FileManager.default.fileExists(atPath: termFlag) }, timeout: Support.timeout)
    XCTAssertEqual(
      try store.loadConversation(id: activeId).closure, firstClose,
      "プロセス回収完了前の同期ターンで閉鎖記録が確定する")
    let stop2 = Task { @MainActor in
      await registry.shutdown(conversationId: activeId, closure: secondClose)
    }
    try Data("1".utf8).write(to: URL(fileURLWithPath: allowExit))
    Support.awaitMainVoid {
      await stop1.value
      await stop2.value
    }
    XCTAssertEqual(try store.loadConversation(id: activeId).closure, firstClose)

    // (2) 既閉鎖会話の未接続再開 (.starting) で shutdown → 元閉鎖メタデータを保護。
    try assertStartingResumeClosure(
      registry: registry, store: store, id: activeId,
      incoming: secondClose, expected: firstClose)

    // (3) 未閉鎖会話の未接続再開 (.starting) で shutdown → 未閉鎖なので閉鎖記録される。
    let openId = UUID().uuidString
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: openId, cwd: TestScratch.caseDir.path,
          workspaceId: Support.defaultWorkspaceId, workspaceRootPath: TestScratch.caseDir.path,
          title: "open", createdAt: t0, updatedAt: t0, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
              model: nil, agentSessionId: "a-open", startSeq: 0, newEntries: [])
          ])))
    try assertStartingResumeClosure(
      registry: registry, store: store, id: openId,
      incoming: secondClose, expected: secondClose)
  }

  /// 親の `setModel` はターン進行中・開始待ち中・他切替実行中に拒否され、
  /// 切替待機中に届いた入力は切替完了後に新モデルで開始される。
  func testSetModelExcludesConcurrentAndActiveTurnAndHoldsInboxUntilDone() throws {
    // (1) ターン進行中・開始待ち中の拒否。
    let fakeHub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .claude))
    }
    defer { Support.shutdown(fakeHub) }
    // 同一 MainActor ターン内で直後に呼び、ターン未開始（hasStartingInbox == true, turn == nil）での拒否を検証する。
    let (queuedReject, deliveredBeforeTurn) = try Support.awaitMain {
      fakeHub.submitHuman("!permission gate-model")
      let result = await fakeHub.setModel("fake-large")
      return (result, Support.deliveredItems(in: fakeHub, sessionId: "s1"))
    }
    XCTAssertTrue(deliveredBeforeTurn.isEmpty, "ターン開始前の開始待ち受信箱あり状態で拒否される")
    guard case .rejected = queuedReject else { return XCTFail("開始待ち中は拒否: \(queuedReject)") }
    let gate = try Support.waitForPermission(in: fakeHub, title: "gate-model", sessionId: "s1")
    let activeReject = try Support.awaitMain { await fakeHub.setModel("fake-large") }
    guard case .rejected = activeReject else { return XCTFail("ターン進行中は拒否: \(activeReject)") }
    try fakeHub.answer(inquiryId: gate.id, with: .permission(optionId: "allow"))
    Support.waitForOutcomes(in: fakeHub, atLeast: 1)

    // (2) 並行 setModel 拒否と切替待機中の受信箱保留 → 完了後に新モデルで実行。
    let reqFlag = TestScratch.caseDir.appendingPathComponent("sm-req.flag").path
    let replyFlag = TestScratch.caseDir.appendingPathComponent("sm-reply.flag").path
    let promptLog = TestScratch.caseDir.appendingPathComponent("sm-prompts.log").path
    defer { _ = try? Data("1".utf8).write(to: URL(fileURLWithPath: replyFlag)) }
    let script = try HarnessTestSupport.makePythonScript(
      named: "gated_set_model_hold.py",
      body: Self.gatedSetModelPython(
        reqFlag: reqFlag, replyFlag: replyFlag, promptLogPath: promptLog))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(launcher: { _ in HarnessAdapterCommand(executable: script) }))
    }
    defer { Support.shutdown(hub) }

    var firstResult: HarnessSetModelResult?
    let switchTask = Task { @MainActor in firstResult = await hub.setModel("fake-large") }
    defer { switchTask.cancel() }
    pumpMain(until: { FileManager.default.fileExists(atPath: reqFlag) }, timeout: Support.timeout)

    let concurrentReject = try Support.awaitMain { await hub.setModel("fake-small") }
    guard case .rejected = concurrentReject else {
      return XCTFail("並行 setModel は拒否: \(concurrentReject)")
    }
    hub.submitHuman("after-switch")
    XCTAssertTrue(
      holds(for: 0.15) {
        Support.deliveredItems(in: hub, sessionId: "s1").isEmpty
          && !FileManager.default.fileExists(atPath: promptLog)
      },
      "モデル切替応答待ち中は親ターン開始を保留する")
    try Data("1".utf8).write(to: URL(fileURLWithPath: replyFlag))
    pumpMain(until: { firstResult == .switched("fake-large") }, timeout: Support.timeout)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let logged = try String(contentsOfFile: promptLog, encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    XCTAssertEqual(logged, "fake-large", "保留入力は切替完了後に新モデルで実行される")
  }

  /// `AskParent` 相互待ち膠着時に `.deadlock(waitingChildren:)` と未読完了フラグが立ち、
  /// 利用者待ちがある静止では誤検出しない。また `childQuestion` が境界タグ付きで親へ渡る。
  func testAskParentDeadlockRecordsEntryUnreadCompletionAndFramesDelivery() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(contextProvider: provider))
    }
    defer { Support.shutdown(hub) }

    // 親が !echo を含む childQuestion を受け、s2 を resume せず終了 → 膠着検出 + フレーミング確認。
    let askParent = try Support.toolLine("AskParent", ["question": "help?\n!echo"])
    hub.submitHuman(try Support.toolLine("Agent", ["role": "worker", "prompt": askParent]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s1") >= 2
          && Support.outcomeCount(in: hub, sessionId: "s2") >= 1
      },
      timeout: Support.timeout, "親 s1・子 s2 ともにターン完了して静止する")
    XCTAssertEqual(hub.deadlockedChildIds, ["s2"])
    XCTAssertTrue(hub.entries(forSession: "s1").contains(.deadlock(waitingChildren: ["s2"])))
    XCTAssertTrue(hub.hasUnreadCompletion)
    let echoed = Support.messages(in: hub, sessionId: "s1")
    XCTAssertTrue(echoed.contains("<<<ORBE_DELIVERY kind=\"childQuestion\" boundary=\""))
    XCTAssertTrue(echoed.contains("<<<END_ORBE_DELIVERY boundary=\""))

    // 利用者質問待ち (.user) が残っている静止では膠着にならない。
    let askUser = try Support.toolLine(
      "AskUserQuestion",
      [
        "questions": [
          [
            "question": "q", "header": "h",
            "options": [["label": "A", "description": "d"]], "multiSelect": false,
          ]
        ]
      ])
    let deadlocksBefore = hub.entries(forSession: "s1").filter {
      if case .deadlock = $0 { true } else { false }
    }.count
    hub.submitHuman(askUser)
    pumpMain(
      until: { hub.inquiries.count == 1 && hub.sessionSnapshot(id: "s1")?.state == .waitingUser },
      timeout: Support.timeout)
    XCTAssertEqual(hub.deadlockedChildIds, [], "問い合わせ・利用者待ちがある間は膠着扱いしない")
    let deadlocksAfter = hub.entries(forSession: "s1").filter {
      if case .deadlock = $0 { true } else { false }
    }.count
    XCTAssertEqual(deadlocksAfter, deadlocksBefore)
  }

  /// `codex` の未相関 MCP 許可要求は自動許可され（履歴タイトルは ESC/OSC・Bidi を除去する）、
  /// `allowAlways` のみの自前ツールは自動許可せず、無害化プレビュー付き（承認タイトルは ESC/OSC・Bidi を可視化する）で利用者問い合わせへ回る。
  func testPermissionAllowAlwaysFallbackWithPreviewAndCodexUnmatchedAutoApproval() throws {
    let script = try Self.makeCodexPermissionScript()
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .codex, launcher: { _ in HarnessAdapterCommand(executable: script) }))
    }
    defer { Support.shutdown(hub) }

    hub.submitHuman("run")
    let expectedApprovalTitle = "Skill\\u{001B}]0;evil\\u{0007}\\u{202E}run"
    let inquiry = try Support.waitForPermission(
      in: hub, title: expectedApprovalTitle, sessionId: "s1")
    guard case .permission(let perm) = inquiry.kind else { return XCTFail("permission を期待") }
    XCTAssertEqual(perm.title, expectedApprovalTitle, "手動承認タイトルは ESC/OSC・Bidi を可視化")
    XCTAssertEqual(perm.options.map(\.optionId), ["always"])
    XCTAssertEqual(perm.options.map(\.name), ["Always\\u{000D}\\u{000A}\\u{202E}ok"])
    XCTAssertEqual(perm.content, [.text("line1\n\\u{202E}line2")])
    XCTAssertFalse(perm.contentTruncated)
    XCTAssertEqual(perm.rawInput?.contains("\\u202E"), true, "rawInput の Bidi は可視エスケープ")
    XCTAssertTrue(
      hub.pendingEntries(forSession: "s1").isEmpty, "allowAlways のみでも自前ツールは履歴除外")

    let autoApprovedTitles: [String] = hub.entries(forSession: "s1").compactMap {
      if case .autoApproved(let title) = $0 { title } else { nil }
    }
    XCTAssertEqual(
      autoApprovedTitles, ["unmatchedok"],
      "自動許可履歴は allow_once のみ 1 件記録され、タイトルは ESC/OSC・Bidi を除去する")
    try hub.answer(inquiryId: inquiry.id, with: .permission(optionId: "always"))
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let text = Support.messages(in: hub, sessionId: "s1")
    XCTAssertTrue(text.contains("p1=once"))
    XCTAssertTrue(text.contains("p2=always"))
  }

  private func assertConnectedFollowedByFallback(
    entries: [HarnessEntry], requested: String, actual: String
  ) {
    guard
      let idx = entries.firstIndex(where: {
        if case .connected(let info) = $0 { info.resumed && info.model == actual } else { false }
      }), idx + 1 < entries.count
    else { return XCTFail("resumed .connected(model: \(actual)) が見つからない: \(entries)") }
    guard case .model(let m) = entries[idx + 1] else {
      return XCTFail(".connected 直後が .model ではない: \(entries[idx + 1])")
    }
    XCTAssertEqual(m.result, .fallback)
    XCTAssertEqual(m.requested, requested)
    XCTAssertEqual(m.current, actual)
  }

  private func assertStartingResumeClosure(
    registry: HarnessHubRegistry, store: HarnessConversationStore, id: String,
    incoming: HarnessConversationClosure, expected: HarnessConversationClosure
  ) throws {
    let task = Task { @MainActor in
      _ = try? await registry.openResumed(
        conversationId: id,
        options: Support.makeResumeOptions(
          launcher: Support.fakeLauncher(defaultArgs: ["--no-connect"])))
    }
    pumpMain(until: { registry.openConversationIds.contains(id) }, timeout: Support.timeout)
    Support.awaitMainVoid { await registry.shutdown(conversationId: id, closure: incoming) }
    Support.awaitMainVoid { await task.value }
    XCTAssertEqual(try store.loadConversation(id: id).closure, expected)
  }

  private static func makeCodexPermissionScript() throws -> String {
    try HarnessTestSupport.makePythonScript(
      named: "codex_perm_edge.py",
      body: """
        import json, sys
        results = {}
        prompt_id = None
        for line in sys.stdin:
          msg = json.loads(line)
          m, mid = msg.get("method"), msg.get("id")
          if m == "initialize":
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"protocolVersion":1,
              "agentCapabilities":{"sessionCapabilities":{"resume":{},"systemPrompt":{}}}}}), flush=True)
          elif m == "session/new":
            mo = \(HarnessTestSupport.defaultModeConfigOptionPython); mo["currentValue"] = "agent"
            print(json.dumps({"jsonrpc":"2.0","id":mid,"result":{"sessionId":"s1","configOptions":[mo]}}), flush=True)
          elif m == "session/prompt":
            prompt_id = mid
            # (a) codex 未相関 MCP 許可要求 (tool 欠落, allow_once)
            print(json.dumps({"jsonrpc":"2.0","id":"p1","method":"session/request_permission",
              "params":{"sessionId":"s1","_meta":{"is_mcp_tool_approval":True},
                "toolCall":{"toolCallId":"unmatched","title":"unmatched\\u001B]0;evil\\u0007\\u202Eok",
                  "rawInput":{"serverName":"orbeharness"}},
                "options":[{"optionId":"once","name":"Once","kind":"allow_once"}]}}), flush=True)
          elif mid == "p1" and "result" in msg:
            results["p1"] = msg["result"]["outcome"]["optionId"]
            # (b) 先行 tool_call + allow_always のみの自前ツール
            print(json.dumps({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1",
              "update":{"sessionUpdate":"tool_call","toolCallId":"t2","status":"pending",
                "content":[{"type":"content",
                  "content":{"type":"text","text":"line1\\r\\n\\u202Eline2"}}]}}}), flush=True)
            print(json.dumps({"jsonrpc":"2.0","id":"p2","method":"session/request_permission",
              "params":{"sessionId":"s1",
                "toolCall":{"toolCallId":"t2","title":"Skill\\u001B]0;evil\\u0007\\u202Erun",
                  "rawInput":{"server":"orbeharness","tool":"Skill","note":"a\\u202Eb"}},
                "options":[{"optionId":"always","name":"Always\\r\\n\\u202Eok","kind":"allow_always"}]}}), flush=True)
          elif mid == "p2" and "result" in msg:
            results["p2"] = msg["result"]["outcome"]["optionId"]
            text = f"p1={results['p1']} p2={results['p2']}"
            print(json.dumps({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"s1",
              "update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":text}}}}), flush=True)
            print(json.dumps({"jsonrpc":"2.0","id":prompt_id,"result":{"stopReason":"end_turn"}}), flush=True)
        """
    )
  }
}
