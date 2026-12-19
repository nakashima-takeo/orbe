import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 自動引き継ぎの境界（`agy` の警告文言を履歴へ残さないこと・子の枯渇で親が止まらないこと・自動引き継ぎを
/// 無効にした子の即失敗・再起動で回復待ちを再開しないこと）を守る。
///
/// 壊れると何が起きるか: 利用枠の警告が回答として履歴と DB に残り引き継ぎ先へ渡る、子が枯渇したまま親が
/// 子待ちで止まり続ける、明示指定の子が黙って別の CLI へ移る、再起動のたびに古い待機から勝手にターンを再開する。
extension HarnessAutoFallbackEngineTests {
  private func startAgyHub(
    chain: [HarnessFallbackCandidate]?
  ) throws -> HarnessHub {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .agy, model: "fake-small"))
    }
    hub.agyQuotaVerifier = { _ in .exhausted(poolId: "gemini", resetsAt: nil) }
    if let chain { HarnessFallbackWorld(chain: chain).install(on: hub) }
    return hub
  }

  /// 裏取りで上限到達と確定した `agy` の警告は、チャンクの境界で分かれて届いても発話から切り落とし、確定履歴に
  /// 残さない。警告だけの発話は発話ごと残さない。
  func testVerifiedAgyWarningIsTrimmedFromTranscript() throws {
    let hub = try startAgyHub(chain: nil)
    defer { Support.shutdown(hub) }

    hub.submitHuman(
      """
      !say-json "回答の途中です。\\n"
      !say ⚠
      !say  Quota exceeded.
      """)
    Support.waitForOutcomes(in: hub, atLeast: 1)
    hub.submitHuman("!say ⚠ Quota exceeded.")
    Support.waitForOutcomes(in: hub, atLeast: 2)

    let messages = Probe.entries(hub).compactMap { entry -> String? in
      if case .message(let text) = entry { return text }
      return nil
    }
    XCTAssertEqual(messages.count, 1, "警告だけの発話は残さない: \(messages)")
    XCTAssertTrue(messages.first?.hasPrefix("回答の途中です。") == true)
    XCTAssertFalse(messages.joined().contains("⚠"))
    XCTAssertFalse(messages.joined().contains("Quota exceeded"))
    XCTAssertNil(hub.pendingEntries(forSession: "s1").first, "進行中の発話にも残さない")
  }

  /// 警告を切り落とした後に同じ CLI の次の候補へ切り替え、同じ論理ターンを続ける。続けた後の発話にも警告は無い。
  func testAgyWarningTrimmedBeforeAutoFallbackContinues() throws {
    let hub = try startAgyHub(chain: [Support.fake(.agy), Support.fake(.agy, "fake-large")])
    defer { Support.shutdown(hub) }

    hub.submitHuman(
      """
      !say-json "前半の回答です。\\n"
      !say ⚠ Quota exceeded.
      """)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    XCTAssertEqual(Probe.modelSwitches(hub).map(\.current), ["fake-large"])
    XCTAssertFalse(Support.messages(in: hub, sessionId: "s1").contains("⚠"))
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("続行したターンは完了する: \(Probe.outcomes(hub))")
    }
  }

  /// 警告は進行中の発話の最後の 1 つだけを切り落とす。前の発話にある同じ形の行は、別の発話として確定したまま残す。
  func testAgyWarningTrimCutsOnlyTheActiveSpeech() throws {
    let hub = try startAgyHub(chain: nil)
    defer { Support.shutdown(hub) }

    hub.submitHuman(
      """
      !say-json "前の発話です。\\n⚠ 注意書きの行です。\\n"
      !ran ls
      !say-json "最後の回答です。\\n"
      !say ⚠ Quota exceeded.
      """)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    let messages = Probe.entries(hub).compactMap { entry -> String? in
      if case .message(let text) = entry { return text }
      return nil
    }
    XCTAssertEqual(messages.count, 2, "発話の数: \(messages)")
    XCTAssertEqual(messages.first, "前の発話です。\n⚠ 注意書きの行です。\n")
    XCTAssertEqual(messages.last, "最後の回答です。")
  }

  /// 子の配信済みターンが上限に達し、全候補が温存・アダプタ不可だけなら、子を詳細付きの失敗で止めて親へ報告し、親は子待ちで止まらない。
  func testChildExhaustionWithoutLimitFailsChildAndParentContinues() throws {
    let provider = StubHarnessContextProvider()
    provider.registerRole(.init(identity: .init(name: "worker", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, model: "fake-small", contextProvider: provider))
    }
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude)])
    world.roleChains = ["worker": [Support.fake(.codex)]]
    world.install(on: hub)
    hub.onUsageSignal = { signal in
      if case .quotaExceeded(.codex, _, _) = signal { world.availableAdapters = [.claude] }
    }

    hub.submitHuman(
      try Support.toolLine("Agent", ["role": "worker", "prompt": "!prompt-error -32003 {}"]))
    pumpMain(
      until: {
        Support.outcomeCount(in: hub, sessionId: "s2") >= 1
          && Support.outcomeCount(in: hub, sessionId: "s1") >= 2
      },
      timeout: Support.timeout, "子の失敗の報告と親の続行")

    guard case .failed(_, _, let detail?) = Probe.outcomes(hub, "s2").last else {
      return XCTFail("子は全候補枯渇の詳細付きで失敗する: \(Probe.outcomes(hub, "s2"))")
    }
    XCTAssertEqual(detail.candidates.map(\.reason), [.adapterUnavailable])
    XCTAssertFalse(Probe.isWaitingRecovery(hub, "s2"))
    XCTAssertNotEqual(hub.sessionSnapshot(id: "s1")?.state, .waitingChild)
  }

  /// 自動引き継ぎを無効にした子は、指定の CLI・モデルが使えなければ切り替えずに即座に失敗する。
  func testAutoFallbackDisabledChildFailsWithoutSwitching() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let id = try seedConversationWithPinnedChild(store: store)
    let hub = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id, options: Support.makeResumeOptions(store: store))
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.claude), Support.fake(.agy)])
    world.install(on: hub)
    world.exhaust(.codex)
    let child = try XCTUnwrap(hub.sessionList.first { $0.id == "s2" })
    XCTAssertTrue(child.autoFallbackDisabled)

    let outcome = try Support.awaitMain { await hub.autoFallbackBeforeTurn(child) }

    XCTAssertEqual(outcome, .handled)
    guard case .failed(let reason, _, let detail?) = Probe.outcomes(hub, "s2").last else {
      return XCTFail("子は即座に失敗する: \(Probe.outcomes(hub, "s2"))")
    }
    XCTAssertEqual(reason, HarnessMessages.fallbackDisabledUnavailableReason)
    XCTAssertEqual(detail.candidates.map(\.kind), [.codex], "優先順の他の候補を試さない")
    XCTAssertEqual(child.kind, .codex)
    XCTAssertTrue(Probe.handoffs(hub, "s2").isEmpty)
  }

  /// 回復待ちはメモリ上だけに持ち、再起動した会話は待機を再開しない（枯渇ログは過去ログとして残る）。
  func testRecoveryWaitIsNotResumedAfterRestart() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(kind: .claude, model: "fake-small", store: store))
    }
    HarnessFallbackWorld(chain: [Support.fake(.claude)]).install(on: hub)
    hub.submitHuman("!say 途中\n!prompt-error -32003 {}")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    let id = hub.conversationId
    Support.awaitMainVoid { await registry.shutdown(conversationId: id) }

    let resumed = try Support.awaitMain {
      try await registry.openResumed(
        conversationId: id, options: Support.makeResumeOptions(store: store))
    }
    XCTAssertFalse(Probe.isWaitingRecovery(resumed))
    XCTAssertNotEqual(resumed.sessionSnapshot(id: "s1")?.state, .waitingRecovery)
    XCTAssertEqual(Probe.exhaustedLogs(resumed).map(\.mode), [.waitingRecovery])
    XCTAssertEqual(Probe.deliveredCount(resumed), 1, "再起動で未完のターンを送り直さない")
  }

  /// 自動引き継ぎを無効にした子は、ハブの DB 同期で初めて書き出すときにその指定を保存し、開き直しても保つ。
  func testHubFlushPersistsAutoFallbackDisabledChild() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let now = Date()
    let saved = HarnessSavedConversation(
      id: UUID().uuidString, cwd: TestScratch.caseDir.path,
      workspaceId: Support.defaultWorkspaceId, workspaceRootPath: TestScratch.caseDir.path,
      title: "明示指定の子", createdAt: now, updatedAt: now, closure: nil,
      sessions: [
        .init(
          id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
          model: "fake-small", agentSessionId: "agent-s1", entries: [.message(text: "親")]),
        .init(
          id: "s2", seq: 2, kind: .codex, parentId: "s1", role: nil, roleSource: nil,
          model: "fake-small", agentSessionId: "agent-s2", autoFallbackDisabled: true,
          entries: [.message(text: "子")]),
      ])
    let hub = try HarnessHub.makeResumed(
      saved: saved, options: Support.makeResumeOptions(store: store))
    defer { Support.shutdown(hub) }

    // 未保存の会話として、全セッションを初めて書き出す。
    hub.writtenCounts.removeAll()
    hub.recorderAttached = true
    hub.flushDatabaseIfReady()

    let reloaded = try store.loadConversation(id: saved.id)
    XCTAssertEqual(reloaded.sessions.map(\.autoFallbackDisabled), [false, true])
  }

  private func seedConversationWithPinnedChild(store: HarnessConversationStore) throws -> String {
    let id = UUID().uuidString
    let now = Date()
    let ok = store.syncConversation(
      .init(
        conversationId: id, cwd: TestScratch.caseDir.path,
        workspaceId: Support.defaultWorkspaceId, workspaceRootPath: TestScratch.caseDir.path,
        title: "明示指定の子", createdAt: now, updatedAt: now, clearClosure: false,
        sessions: [
          .init(
            id: "s1", seq: 1, kind: .claude, parentId: nil, role: nil, roleSource: nil,
            model: "fake-small", agentSessionId: "agent-s1", startSeq: 0,
            newEntries: [.message(text: "親")]),
          .init(
            id: "s2", seq: 2, kind: .codex, parentId: "s1", role: nil, roleSource: nil,
            model: "fake-small", agentSessionId: "agent-s2", autoFallbackDisabled: true,
            startSeq: 0, newEntries: [.message(text: "子")]),
        ]))
    XCTAssertTrue(ok)
    return id
  }
}
