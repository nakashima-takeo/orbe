import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private func setupWaitingCodexHub(
    in registry: HarnessHubRegistry,
    script: String,
    resetText: String,
    opusUsed: String,
    claudeQuota: HarnessCLIQuota? = nil,
    onPolicyFetch: (() -> Void)? = nil
  ) throws -> (HarnessHub, HarnessFallbackWorld) {
    let hub = try openRegistryCodexHub(
      in: registry, script: script, resetText: resetText, opusUsed: opusUsed)
    let world = enterRecoveryWait(
      on: hub, in: registry, claudeQuota: claudeQuota, onPolicyFetch: onPolicyFetch)
    return (hub, world)
  }

  private func enterRecoveryWait(
    on hub: HarnessHub,
    in registry: HarnessHubRegistry,
    claudeQuota: HarnessCLIQuota? = nil,
    onPolicyFetch: (() -> Void)? = nil
  ) -> HarnessFallbackWorld {
    let world = HarnessFallbackWorld(
      chain: [Support.fake(.codex), Support.fake(.claude, "default")])
    installRegistryWorld(world, on: hub, registry: registry, onPolicyFetch: onPolicyFetch)
    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.exhaust(.codex, resetsIn: 3_600)
    if let claudeQuota {
      world.quotas[.claude] = claudeQuota
    } else {
      world.exhaust(.claude, resetsIn: 3_600)
    }
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")
    return world
  }

  func testAdapterChangeDuringQuotaRequestDiscardsStaleResultAndReprobesClaude() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    let script = try makeClaudeDefaultQuotaScript()
    let resetText = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let oldRequest = TestScratch.caseDir.appendingPathComponent("old-quota")
    let newRequest = TestScratch.caseDir.appendingPathComponent("new-quota")
    var arguments = ["Opus 4.6", resetText, "100", oldRequest.path]
    let hub = try Support.awaitMain {
      _ = try await registry.openNew(
        Support.makeOptions(
          kind: .claude, model: "default",
          launcher: { _ in
            HarnessAdapterCommand(executable: script, arguments: ["Sonnet 4.6", resetText, "10"])
          }))
      return try await registry.openNew(
        Support.makeOptions(
          kind: .codex, model: "fake-small",
          launcher: { kind in
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            return HarnessAdapterCommand(executable: script, arguments: arguments)
          }))
    }
    let world = enterRecoveryWait(on: hub, in: registry)
    let sonnet = claudeDefaultChoice("Sonnet 4.6")
    XCTAssertEqual(registry.liveModelChoice(for: .claude), sonnet)
    world.recover(.claude)
    let quota = world.quotas[.claude]
    world.fireLatestTimer()
    pumpMain(until: { FileManager.default.fileExists(atPath: oldRequest.path) }, "変更前の利用枠取得")
    XCTAssertEqual(hub.rootSession.recoveryWait?.isProbing, true)
    arguments = ["Sonnet 4.6", resetText, "10", newRequest.path]
    registry.broadcastFallbackPolicyChange(.adapterConfiguration([.claude]))
    XCTAssertEqual(
      hub.rootSession.recoveryWait?.deferredPolicyChange, .adapterConfiguration([.claude]))
    try FileManager.default.removeItem(at: oldRequest)

    pumpMain(
      until: {
        FileManager.default.fileExists(atPath: newRequest.path) || hub.rootSession.pumpTask == nil
      }, timeout: Support.timeout, "構成変更後の再判定")
    XCTAssertNil(hub.verifiedModelChoice(for: .claude))
    XCTAssertEqual(registry.cachedModelChoice(for: .claude), sonnet)
    XCTAssertEqual(store.modelChoice(for: .claude), sonnet)
    XCTAssertEqual(world.quotas[.claude], quota)
    guard FileManager.default.fileExists(atPath: newRequest.path) else {
      return XCTFail("変更後のアダプタによる利用枠の再確認が未実行")
    }
    try FileManager.default.removeItem(at: newRequest)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.claude])
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }

  func testClaudeDefaultRecoveryUsesNewProbeCacheWhenNoClaudeSessionIsLive() throws {
    let registry = HarnessHubRegistry()
    defer { Support.shutdownAll(registry) }
    let resetText = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let (hub, world) = try setupWaitingCodexHub(
      in: registry, script: makeClaudeDefaultQuotaScript(), resetText: resetText, opusUsed: "100")
    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(
      until: { world.timers.count == 2 && world.pendingTimers.count == 1 },
      timeout: Support.timeout, "Opus 週間枠の回復待ち")
    XCTAssertNil(registry.liveModelChoice(for: .claude))
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Opus 4.6")

    var observed: [String?] = []
    registry.onQuotaModelHintsChanged = { [weak registry] _ in
      observed.append(registry?.quotaModelHints(preferredHub: hub).claudeDefaultDescription)
    }
    XCTAssertEqual(
      registry.commitModelCache(
        kind: .claude, choice: claudeDefaultChoice("Sonnet 4.6"), origin: .acp), .saved)
    XCTAssertEqual(observed, ["Sonnet 4.6"])
    XCTAssertNil(hub.verifiedModelChoice(for: .claude))
    XCTAssertEqual(
      registry.quotaModelHints(preferredHub: hub).claudeDefaultDescription, "Sonnet 4.6")
  }

  func testAgentFallsBackWhenVerifiedClaudeDefaultWeeklyQuotaIsExhausted() throws {
    let (hub, world) = try startHub(
      kind: .codex, chain: [Support.fake(.codex), Support.fake(.claude, "default")])
    defer { Support.shutdown(hub) }
    world.modelHints = HarnessQuotaModelHints(claudeDefaultDescription: "Sonnet 4.6")
    world.quotas[.claude] = HarnessFallbackFixtures.quota(
      .claude, pools: [HarnessFallbackFixtures.pool("seven_day_opus", weekly: 100)])
    hub.recordModelChoice(
      claudeDefaultChoice("Opus 4.6"), for: .claude, isRecoveryVerification: true)

    hub.submitHuman(
      try Support.toolLine("Agent", ["cli": "claude", "model": "default", "prompt": "!say ok"]))
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(hub.sessionSnapshot(id: "s2")?.kind, .codex)
    let response = Support.messages(in: hub, sessionId: "s1")
    XCTAssertTrue(response.contains("claude/default"))
    XCTAssertTrue(response.contains("codex/fake-small"))
  }

  func testVerifierRecordModelChoiceSuppressesSelfReevaluationWhileNotifyingOtherHub() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    XCTAssertEqual(
      registry.commitModelCache(
        kind: .claude, choice: claudeDefaultChoice("Sonnet 4.6"), origin: .acp), .saved)
    let opusReset = HarnessFallbackFixtures.now.addingTimeInterval(900)
    let resetText = iso8601String(opusReset)
    let script = try makeClaudeDefaultQuotaScript()

    var signalSeen = false
    var postSignalPolicyFetches = 0
    var deferredAtSignal: HarnessFallbackPolicyChangeReason?
    var probingAtSignal = false
    let (hub, world) = try setupWaitingCodexHub(
      in: registry, script: script, resetText: resetText, opusUsed: "100",
      onPolicyFetch: { if signalSeen { postSignalPolicyFetches += 1 } })
    let sonnetExhausted = HarnessFallbackFixtures.quota(
      .claude,
      pools: [
        HarnessFallbackFixtures.pool("plan", fiveHour: 10, resetsIn: 3_600),
        HarnessFallbackFixtures.pool("seven_day_sonnet", weekly: 100, resetsIn: 3_600),
      ])
    let (otherHub, _) = try setupWaitingCodexHub(
      in: registry, script: script, resetText: resetText, opusUsed: "10",
      claudeQuota: sonnetExhausted)

    registry.onQuotaModelHintsChanged = { kind in
      signalSeen = true
      probingAtSignal = hub.rootSession.recoveryWait?.isProbing == true
      registry.broadcastFallbackPolicyChange(.modelOptions(kind))
      deferredAtSignal = hub.rootSession.recoveryWait?.deferredPolicyChange
    }

    world.recover(.claude)
    world.fireLatestTimer()
    pumpMain(
      until: { world.timers.count == 2 && world.pendingTimers.count == 1 },
      timeout: Support.timeout, "自セッションの再予約")
    Support.waitForOutcomes(in: otherHub, atLeast: 2)

    XCTAssertTrue(signalSeen)
    XCTAssertTrue(probingAtSignal)
    XCTAssertNil(deferredAtSignal)
    XCTAssertEqual(postSignalPolicyFetches, 3)
    XCTAssertEqual(otherHub.rootSession.kind, .claude)
    XCTAssertFalse(Probe.isWaitingRecovery(otherHub))
  }

  func testProbingPreservesAdapterConfigurationAcrossVerifierModelOptions() throws {
    let store = HarnessConversationStore.open()
    defer { store.close() }
    let registry = HarnessHubRegistry(store: store)
    defer { Support.shutdownAll(registry) }
    XCTAssertEqual(
      registry.commitModelCache(
        kind: .claude, choice: claudeDefaultChoice("Sonnet 4.6"), origin: .acp), .saved)
    let resetText = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let script = try makeClaudeDefaultQuotaScript()
    var codexBroken = true
    var hubRef: HarnessHub?
    var hintSignals = 0
    var deferredAfterHint: HarnessFallbackPolicyChangeReason?
    registry.onQuotaModelHintsChanged = { kind in
      hintSignals += 1
      registry.broadcastFallbackPolicyChange(.modelOptions(kind))
      deferredAfterHint = hubRef?.rootSession.recoveryWait?.deferredPolicyChange
    }
    let hub = try Support.awaitMain {
      try await registry.openNew(
        Support.makeOptions(
          kind: .agy, model: "fake-small",
          launcher: { kind in
            if kind == .codex {
              if codexBroken { throw HarnessAdapterError.adapterNotInstalled(.codex) }
              return try await Support.fakeLauncher()(.codex)
            }
            if kind == .claude {
              codexBroken = false
              hubRef?.handleFallbackPolicyChange(.adapterConfiguration([.codex]))
              return HarnessAdapterCommand(
                executable: script, arguments: ["Opus 4.6", resetText, "100"])
            }
            return try await Support.fakeLauncher()(kind)
          }))
    }
    hubRef = hub
    let world = HarnessFallbackWorld(
      chain: [Support.fake(.agy), Support.fake(.codex), Support.fake(.claude, "default")])
    installRegistryWorld(world, on: hub, registry: registry)

    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.exhaust(.agy, resetsIn: 3_600)
    world.exhaust(.claude, resetsIn: 3_600)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

    world.recover(.claude)
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(hintSignals, 1)
    XCTAssertEqual(deferredAfterHint, .adapterConfiguration([.codex]))
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
  }

  func testExternalPolicyChangesDuringProbePreserveAndUnionAdapterConfiguration() throws {
    var codexLaunches = 0
    let (hub, world) = try startHub(
      kind: .agy, chain: [Support.fake(.agy), Support.fake(.codex)],
      launcher: { kind in
        if kind == .codex {
          codexLaunches += 1
          if codexLaunches <= 2 { throw HarnessAdapterError.adapterNotInstalled(.codex) }
        }
        return try await Support.fakeLauncher()(kind)
      })
    defer { Support.shutdown(hub) }
    defer { world.releaseRefresh() }

    hub.submitHuman("!say 1 回目")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    world.exhaust(.agy, resetsIn: 3_600)
    hub.submitHuman("!say 待機")
    pumpMain(until: { Probe.isWaitingRecovery(hub) }, timeout: Support.timeout, "回復待ちへの移行")

    world.holdsRefresh = true
    world.fireLatestTimer()
    pumpMain(until: { world.isRefreshHeld }, timeout: Support.timeout, "取り直し開始")

    hub.handleFallbackPolicyChange(.settings)
    XCTAssertEqual(hub.rootSession.recoveryWait?.deferredPolicyChange, .settings)
    hub.handleFallbackPolicyChange(.adapterConfiguration([.codex]))
    XCTAssertEqual(
      hub.rootSession.recoveryWait?.deferredPolicyChange, .adapterConfiguration([.codex]))
    hub.handleFallbackPolicyChange(.modelOptions(.claude))
    hub.handleFallbackPolicyChange(.settings)
    hub.handleFallbackPolicyChange(.config(.fallbackPriorities))
    XCTAssertEqual(
      hub.rootSession.recoveryWait?.deferredPolicyChange, .adapterConfiguration([.codex]))
    hub.handleFallbackPolicyChange(.adapterConfiguration([.claude]))
    XCTAssertEqual(
      hub.rootSession.recoveryWait?.deferredPolicyChange,
      .adapterConfiguration([.codex, .claude]))

    world.releaseRefresh()
    Support.waitForOutcomes(in: hub, atLeast: 2)

    XCTAssertEqual(codexLaunches, 3)
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
  }
}
