import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private func startAgyHub() throws -> HarnessHub {
    let hub = try Support.awaitMain {
      try await HarnessHub.start(Support.makeOptions(kind: .agy, model: "fake-small"))
    }
    hub.agyQuotaVerifier = { _, _ in
      HarnessFallbackFixtures.verifiedAgyExhaustion(
        HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil))
    }
    return hub
  }

  func testVerifiedAgyWarningIsTrimmedFromTranscript() throws {
    let hub = try startAgyHub()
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

  func testVerifiedAgyQuotaDeterminesHandoffAfterAnotherWorkspaceRefreshes() throws {
    let thirdParty = "claude-sonnet-4"
    let chain = [
      Support.fake(.agy, "gemini-flash"), Support.fake(.agy, thirdParty), Support.fake(.codex),
    ]
    let launcher = Support.fakeLauncher(argsByKind: [
      .agy: ["--add-model", "gemini-pro", "--add-model", "gemini-flash", "--add-model", thirdParty]
    ])
    let exhausted = HarnessFallbackFixtures.pool("gemini", label: "A", fiveHour: 100)
    let other = HarnessFallbackFixtures.pool("gemini", label: "B", fiveHour: 10)
    let otherAdapter = HarnessAdapterCommand(executable: "b", arguments: ["acp"])
    for thirdPartyUsage in [10, 100] {
      let (hub, world) = try startHub(
        kind: .agy, model: "gemini-pro", chain: chain, launcher: launcher)
      defer { Support.shutdown(hub) }
      let provider = StubHarnessUsageProvider()
      let store = HarnessUsageStore(provider: provider)
      store.now = { world.now }
      store.customAdapterCommandProvider = { $0 == .agy ? "b acp" : nil }
      let separate = HarnessFallbackFixtures.pool("3p", fiveHour: thirdPartyUsage)
      hub.agyQuotaVerifier = { model, usage in
        let launched = usage.adapterCommand
        store.agyAdapterCommandProvider = { $0 == "a acp" ? launched : otherAdapter }
        provider.outcomes.set([.agy: .loaded(pools: [exhausted, separate], overage: nil)])
        let result = await store.verifyAgyQuotaExhaustion(
          forModel: model, workspaceId: hub.workspaceId,
          usage: .init(
            customAdapterCommand: "a acp", adapterCommand: launched, command: .init(executable: "a")
          ))
        provider.outcomes.set([.agy: .loaded(pools: [other], overage: nil)])
        let second = await store.verifyAgyQuotaExhaustion(
          forModel: model, workspaceId: UUID(),
          usage: .init(
            customAdapterCommand: "b acp", adapterCommand: otherAdapter,
            command: .init(executable: "b")))
        XCTAssertEqual(second, .notExhausted)
        world.quotas = store.quotasByKind
        return result
      }
      hub.submitHuman("!say-json \"前半の回答です。\\n\"\n!say ⚠ Quota exceeded.")
      Support.waitForOutcomes(in: hub, atLeast: 1)
      XCTAssertEqual(provider.calls.get().map(\.command), ["a acp", "b acp"])
      XCTAssertEqual(store.quota(for: .agy).pools, [other])
      try assertAgyVerifiedOutcome(
        in: hub, thirdParty: thirdParty, thirdPartyUsage: thirdPartyUsage)
    }
  }

  private func assertAgyVerifiedOutcome(
    in hub: HarnessHub, thirdParty: String, thirdPartyUsage: Int
  ) throws {
    if thirdPartyUsage < 100 {
      XCTAssertEqual(Probe.modelSwitches(hub).map(\.current), [thirdParty])
      XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.model, thirdParty)
    } else {
      let handoff = try XCTUnwrap(Probe.handoffs(hub).first)
      XCTAssertEqual(handoff.toKind, .codex)
      XCTAssertEqual(handoff.candidateRank, 3)
      XCTAssertEqual(
        handoff.reasonPoolLabel, "A \(HarnessUsagePresentation.windowLabel(.fiveHour))")
    }
    XCTAssertEqual(messagesBeforeHandoff(in: hub), ["前半の回答です。"])
    guard case .completed = Probe.outcomes(hub).last else {
      return XCTFail("引き継ぎ後のターンが完了しません。")
    }
  }

  private func messagesBeforeHandoff(in hub: HarnessHub) -> [String] {
    let entries = Probe.entries(hub).prefix {
      if case .parentHandoff = $0 { return false }
      return true
    }
    return entries.compactMap { entry in
      if case .message(let text) = entry { return text }
      return nil
    }
  }

  func testAgyWarningTrimCutsOnlyTheActiveSpeech() throws {
    let hub = try startAgyHub()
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

  func testChildExhaustionWithoutLimitFailsChildAndParentContinues() throws {
    let provider = StubHarnessContextProvider()
    provider.registerAgent(.init(identity: .init(name: "worker", source: .user)))
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(kind: .claude, model: "fake-small", contextProvider: provider))
    }
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(chain: [Support.fake(.codex)])
    world.install(on: hub)
    hub.onUsageSignal = { signal in
      if case .quotaExceeded(.codex, _, _, _, _) = signal { world.availableAdapters = [.claude] }
    }

    hub.submitHuman(
      try Support.toolLine("Agent", ["agent": "worker", "prompt": "!prompt-error -32003 {}"]))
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
            id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
            model: "fake-small", agentSessionId: "agent-s1", startSeq: 0,
            newEntries: [.message(text: "親")]),
          .init(
            id: "s2", seq: 2, kind: .codex, parentId: "s1", agent: nil, agentSource: nil,
            model: "fake-small", agentSessionId: "agent-s2", autoFallbackDisabled: true,
            startSeq: 0, newEntries: [.message(text: "子")]),
        ]))
    XCTAssertTrue(ok)
    return id
  }
}
