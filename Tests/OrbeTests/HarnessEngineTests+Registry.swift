import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話レジストリの 3 状態管理、並行会話、遅延 DB 作成、`shutdown` 合流と `shutdownAll`、
/// `closing` 終端遮断、および親予期せぬ終了の致命終端の検証。
extension HarnessEngineTests {
  private typealias Support = HarnessEngineTestSupport

  // MARK: - 遅延作成・並行会話・3 状態レジストリ

  /// 空会話は初回入力配信まで DB 作成されず、複数会話を並行実行でき、
  /// 3 状態（`.starting`/`.active`/`.stopping`）すべてで二重起動と削除を拒否する。
  func testLazyMaterializationConcurrentConversationsAndRegistryThreeStates() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }

    try assertEmptyConversationNotMaterialized(registry: registry, store: store)

    let idA = UUID().uuidString
    let idB = UUID().uuidString
    let hubA = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: idA))
    }
    let hubB = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: idB))
    }
    XCTAssertTrue(registry.activeHub(for: idA.lowercased()) === hubA)
    assertAlreadyOpenAndDeleteBlocked(registry: registry, id: idA)
    hubA.submitHuman("!say conv-a")
    hubB.submitHuman("!say conv-b")
    Support.waitForOutcomes(in: hubA, atLeast: 1)
    Support.waitForOutcomes(in: hubB, atLeast: 1)
    XCTAssertEqual(Set(try store.listConversations().map(\.id)), [idA, idB])

    assertStartingAndStoppingStatesBlockOpenAndDelete(registry: registry)
  }

  // MARK: - shutdown 合流・shutdownAll・closing 終端遮断

  /// 重複 `shutdown()` は単一タスクへ合流し、`shutdownAll()` は閉鎖マークなしで全件回収しつつ
  /// 新規起動を拒否し、`prepareShutdown()` 後の `setModel` 復帰記録・キャッシュ更新を遮断する。
  func testShutdownCoalescingShutdownAllAndClosingDropsLateEvents() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    let pidFile = TestScratch.caseDir.appendingPathComponent("grandchild.pid").path

    let hub1 = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          launcher: Support.fakeLauncher(
            defaultArgs: ["--ignore-sigterm", "--spawn-grandchild", pidFile])
        ))
    }
    let grandchildPid = try XCTUnwrap(HarnessTestSupport.waitForPid(atPath: pidFile))
    defer { _ = kill(grandchildPid, SIGKILL) }
    hub1.submitHuman("!say persisted")
    Support.waitForOutcomes(in: hub1, atLeast: 1)

    try assertSetModelReplyDroppedAfterPrepareShutdown(registry: registry)

    var shutdownAllDone = false
    let allTask = Task { @MainActor in
      await registry.shutdownAll()
      shutdownAllDone = true
    }
    pumpMain(until: { registry.isShuttingDown }, timeout: Support.timeout)
    XCTAssertThrowsError(
      try Support.awaitMain { try await registry.openNew(Support.makeOptions()) }
    ) {
      XCTAssertEqual($0 as? HarnessHubError, .registryShuttingDown)
    }
    Support.awaitMainVoid { await hub1.shutdown() }
    XCTAssertTrue(HarnessTestSupport.isProcessGone(grandchildPid), "合流後に孫プロセスも回収済み")
    pumpMain(until: { shutdownAllDone }, timeout: Support.timeout)
    allTask.cancel()

    XCTAssertEqual(try store.listConversations(closedOnly: true), [], "shutdownAll は閉鎖マークしない")
    XCTAssertNil(try store.loadConversation(id: hub1.conversationId).closure)
  }

  // MARK: - 親の予期せぬ終了

  /// 親 `s1` の予期せぬ終了時は同期的に静止・DB 確定し、子プロセス（孫含む）を回収し、
  /// レジストリから除去して `onFatal` / `.fatal` をちょうど 1 回だけ通知する。
  func testRootUnexpectedExitQuiescesReapsChildrenAndEmitsFatalOnce() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let provider = StubHarnessContextProvider()
    provider.registerRole(
      .init(identity: .init(name: "worker", source: .user), assignment: .init(kind: .codex)))

    let childGrandPidFile = TestScratch.caseDir.appendingPathComponent("child-gc.pid").path
    let launcher = Support.fakeLauncher(
      argsByKind: [.codex: ["--ignore-sigterm", "--spawn-grandchild", childGrandPidFile]])
    var callbackFatals: [String] = []
    var eventFatals: [String] = []

    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .claude, launcher: launcher, contextProvider: provider,
          onFatal: { callbackFatals.append($0) }
        ))
    }
    _ = hub.addObserver {
      if case .fatal(let msg) = $0 { eventFatals.append(msg) }
    }

    let spawn = try Support.toolLine("Agent", ["role": "worker", "prompt": "!hang"])
    hub.submitHuman("\(spawn)\n!permission gate-crash\n!crash 42 boom")
    let gate = try Support.waitForPermission(in: hub, title: "gate-crash", sessionId: "s1")
    let gcPid = try XCTUnwrap(HarnessTestSupport.waitForPid(atPath: childGrandPidFile))
    defer { _ = kill(gcPid, SIGKILL) }

    try hub.answer(inquiryId: gate.id, with: .permission(optionId: "allow"))
    pumpMain(
      until: {
        hub.isClosing && !registry.openConversationIds.contains(hub.conversationId)
          && HarnessTestSupport.isProcessGone(gcPid)
      },
      timeout: Support.timeout,
      "親クラッシュで静止・子回収・レジストリ除去が完了する"
    )
    nextTurn()
    XCTAssertEqual(callbackFatals.count, 1)
    XCTAssertEqual(eventFatals.count, 1)
    XCTAssertFalse(hub.hasUnreadCompletion)
    let savedS1 = try XCTUnwrap(store.loadConversation(id: hub.conversationId).sessions.first)
    let exitCancels = savedS1.entries.filter {
      if case .cancelled(cause: .exit, _) = $0 { true } else { false }
    }
    XCTAssertEqual(exitCancels.count, 1, "終了中断記録は最大 1 件に統一する")
  }

  private func assertEmptyConversationNotMaterialized(
    registry: HarnessHubRegistry, store: HarnessConversationStore
  ) throws {
    let emptyId = UUID().uuidString
    let emptyHub = try Support.awaitMain {
      try await registry.openNew(Support.makeOptions(conversationId: emptyId, kind: .claude))
    }
    XCTAssertFalse(emptyHub.isMaterialized)
    XCTAssertEqual(try store.listConversations(), [])
    XCTAssertNotNil(store.modelChoice(for: .claude))
    Support.awaitMainVoid {
      await registry.shutdown(conversationId: emptyId, closure: .init(origin: .gesture))
    }
    XCTAssertEqual(try store.listConversations(), [], "未発言の空会話は DB を汚さない")
  }

  private func assertStartingAndStoppingStatesBlockOpenAndDelete(registry: HarnessHubRegistry) {
    let startingId = UUID().uuidString
    var startError: Error?
    let startTask = Task { @MainActor in
      do {
        _ = try await registry.openNew(
          Support.makeOptions(
            conversationId: startingId,
            launcher: Support.fakeLauncher(defaultArgs: ["--no-connect"])
          ))
      } catch { startError = error }
    }
    pumpMain(until: { registry.openConversationIds.contains(startingId) }, timeout: Support.timeout)
    XCTAssertNil(registry.activeHub(for: startingId))
    assertAlreadyOpenAndDeleteBlocked(registry: registry, id: startingId)
    Support.awaitMainVoid { await registry.shutdown(conversationId: startingId) }
    pumpMain(until: { startError != nil }, timeout: Support.timeout)
    XCTAssertNil(registry.activeHub(for: startingId))
    startTask.cancel()

    let slowId = UUID().uuidString
    _ = try? Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          conversationId: slowId,
          launcher: Support.fakeLauncher(defaultArgs: ["--ignore-sigterm"])
        ))
    }
    let stopTask = Task { @MainActor in await registry.shutdown(conversationId: slowId) }
    pumpMain(
      until: {
        registry.activeHub(for: slowId) == nil && registry.openConversationIds.contains(slowId)
      },
      timeout: Support.timeout
    )
    assertAlreadyOpenAndDeleteBlocked(registry: registry, id: slowId)
    Support.awaitMainVoid { await stopTask.value }
    XCTAssertFalse(registry.openConversationIds.contains(slowId))
  }

  private func assertSetModelReplyDroppedAfterPrepareShutdown(registry: HarnessHubRegistry) throws {
    let reqFlag = TestScratch.caseDir.appendingPathComponent("model-req.flag").path
    let replyFlag = TestScratch.caseDir.appendingPathComponent("model-reply.flag").path
    let script = try HarnessTestSupport.makePythonScript(
      named: "delayed_model.py",
      body: Self.gatedSetModelPython(reqFlag: reqFlag, replyFlag: replyFlag)
    )
    let hub2 = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .codex, launcher: { _ in HarnessAdapterCommand(executable: script) }))
    }
    hub2.submitHuman("hello")
    Support.waitForOutcomes(in: hub2, atLeast: 1)
    let countBefore = hub2.entries(forSession: "s1").count
    var modelResult: HarnessSetModelResult?
    let modelTask = Task { @MainActor in modelResult = await hub2.setModel("fake-large") }
    pumpMain(
      until: { FileManager.default.fileExists(atPath: reqFlag) },
      timeout: Support.timeout,
      "set_config_option がアダプタへ届く"
    )
    hub2.prepareShutdown()
    try Data("go".utf8).write(to: URL(fileURLWithPath: replyFlag))
    pumpMain(until: { modelResult != nil }, timeout: Support.timeout)
    modelTask.cancel()
    guard case .rejected = modelResult else { return XCTFail("終了後の setModel は rejected") }
    XCTAssertEqual(hub2.entries(forSession: "s1").count, countBefore, "closing 後に model 記録しない")
    XCTAssertEqual(registry.cachedModelChoice(for: .codex)?.currentValue, "fake-small")
  }

  private func assertAlreadyOpenAndDeleteBlocked(registry: HarnessHubRegistry, id: String) {
    XCTAssertThrowsError(
      try Support.awaitMain {
        try await registry.openNew(Support.makeOptions(conversationId: id.lowercased()))
      }
    ) { XCTAssertEqual($0 as? HarnessHubError, .conversationAlreadyOpen(id)) }
    XCTAssertThrowsError(
      try Support.awaitMain {
        try await registry.openResumed(conversationId: id, options: Support.makeResumeOptions())
      }
    ) { XCTAssertEqual($0 as? HarnessHubError, .conversationAlreadyOpen(id)) }
    XCTAssertThrowsError(try registry.deleteConversation(id: id)) {
      XCTAssertEqual($0 as? HarnessHubError, .conversationCurrentlyOpen(id))
    }
  }

  private static func gatedSetModelPython(reqFlag: String, replyFlag: String) -> String {
    """
    import json, os, sys, time
    req_flag = \(jsonLiteral(reqFlag))
    reply_flag = \(jsonLiteral(replyFlag))
    opts = [{"id": "model", "name": "Model", "category": "model", "type": "select",
             "currentValue": "fake-small",
             "options": [{"value": "fake-small", "name": "S"}, {"value": "fake-large", "name": "L"}]}]
    for line in sys.stdin:
      msg = json.loads(line)
      method, mid = msg.get("method"), msg.get("id")
      if method == "initialize":
        print(json.dumps({"jsonrpc": "2.0", "id": mid, "result": {
          "protocolVersion": 1, "agentInfo": {"name": "py", "version": "1"},
          "agentCapabilities": {"sessionCapabilities": {"resume": {}, "systemPrompt": {}}}
        }}), flush=True)
      elif method == "session/new":
        print(json.dumps({"jsonrpc": "2.0", "id": mid,
          "result": {"sessionId": "s", "configOptions": opts}}), flush=True)
      elif method == "session/prompt":
        print(json.dumps({"jsonrpc": "2.0", "id": mid,
          "result": {"stopReason": "end_turn"}}), flush=True)
      elif method == "session/set_config_option":
        open(req_flag, "w").close()
        while not os.path.exists(reply_flag):
          time.sleep(0.005)
        opts[0]["currentValue"] = "fake-large"
        print(json.dumps({"jsonrpc": "2.0", "id": mid,
          "result": {"configOptions": opts}}), flush=True)
    """
  }
}
