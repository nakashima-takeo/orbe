import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testNewOpusConnectionUsesOverageWhenNoPlanRemains() throws {
    try assertClaudeSelectionAfterVerification(hasSonnetCandidate: false)
  }

  func testNewOpusConnectionYieldsToUntriedSonnetPlan() throws {
    try assertClaudeSelectionAfterVerification(hasSonnetCandidate: true)
  }

  func testVerifiedOpusOverageResumesAfterSonnetModelMismatch() throws {
    try assertClaudeSelectionAfterVerification(hasSonnetCandidate: true, rejectsSonnet: true)
  }

  private func assertClaudeSelectionAfterVerification(
    hasSonnetCandidate: Bool, rejectsSonnet: Bool = false
  ) throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    runtime.usageStore.now = { HarnessFallbackFixtures.now }
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    try openLiveSonnet(in: runtime, script: script)
    var launches = 0
    let (hub, world) = try deliveredCodexWait(in: runtime) {
      launches += 1
      let behavior = rejectsSonnet && launches == 2 ? "mismatch" : "overage"
      return HarnessAdapterCommand(
        executable: script, arguments: ["Opus 4.6", reset, "100", "", behavior])
    }
    world.overagePolicy = .afterPlan
    let sonnet = "claude-sonnet-4-6"
    if hasSonnetCandidate {
      world.chain = [Support.fake(.claude, "default"), Support.fake(.claude, sonnet)]
      let status = HarnessACPQuotaStatus(pools: [
        HarnessACPQuotaPool(
          poolId: "plan", label: nil, description: nil, state: .exhausted,
          meters: [
            HarnessACPQuotaMeter(
              meterId: "five_hour", label: nil, usedPercent: 100, window: "PT5H",
              resetsAt: nil, status: .exceeded)
          ]),
        HarnessACPQuotaPool(
          poolId: "extra_usage", label: nil, description: nil, state: .available, meters: []),
      ])
      runtime.usageStore.handleSignal(.quotaStatusUpdated(kind: .claude, status: status))
    } else {
      Support.awaitMainVoid { await runtime.usageStore.refresh(kinds: [.claude]).value }
    }
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "新しい接続での利用枠確認")
    XCTAssertEqual(launches, rejectsSonnet ? 3 : (hasSonnetCandidate ? 2 : 1))
    let expected = hasSonnetCandidate && !rejectsSonnet ? sonnet : "default"
    XCTAssertNil(hub.rootExhaustedStopBanner)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toModel), [expected])
    XCTAssertEqual(hub.rootSession.currentModel, expected)
    XCTAssertEqual(hub.rootSession.currentModelChoice?.options.first?.description, "Opus 4.6")
    XCTAssertEqual(Probe.deliveredCount(hub), 1)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    guard case .completed = Probe.outcomes(hub).last else { return XCTFail("回復後のターンが未完了") }
  }

  func testUnsupportedQuotaUsesEarlyExhaustionBeforeHandoff() throws {
    for behavior in ["early-unsupported", "limit-unsupported"] {
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      defer {
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      runtime.usageStore.now = { HarnessFallbackFixtures.now }
      let script = try makeClaudeDefaultQuotaScript()
      let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
      try openLiveSonnet(in: runtime, script: script)
      let prompt = TestScratch.caseDir.appendingPathComponent(behavior)
      var launches = 0
      let (hub, _) = try deliveredCodexWait(in: runtime) {
        launches += 1
        return HarnessAdapterCommand(
          executable: script, arguments: ["Opus 4.6", reset, "100", "", behavior, prompt.path])
      }
      Support.awaitMainVoid { await runtime.usageStore.refresh(kinds: [.claude]).value }
      pumpMain(until: { hub.rootSession.pumpTask == nil }, "未対応応答後の再予約")
      XCTAssertEqual(launches, 1, behavior)
      XCTAssertTrue(Probe.isWaitingRecovery(hub), behavior)
      XCTAssertTrue(Probe.handoffs(hub).isEmpty, behavior)
      XCTAssertEqual(hub.rootSession.kind, .codex, behavior)
      XCTAssertFalse(FileManager.default.fileExists(atPath: prompt.path), behavior)
      let quota = runtime.usageStore.quota(for: .claude)
      XCTAssertEqual(quota.pools.first { $0.id == "seven_day_opus" }?.isExhausted, true, behavior)
    }
  }

  func testRequiredSonnetRejectsSuccessfulResponseWithDefaultModel() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    runtime.usageStore.now = { HarnessFallbackFixtures.now }
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let prompt = TestScratch.caseDir.appendingPathComponent("unexpected-prompt")
    var launches = 0
    let (hub, world) = try deliveredCodexWait(in: runtime) {
      launches += 1
      return HarnessAdapterCommand(
        executable: script, arguments: ["Opus 4.6", reset, "10", "", "mismatch", prompt.path])
    }
    world.chain = [Support.fake(.claude, "claude-sonnet-4-6")]
    world.reserved = [HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus")]
    publishExhaustion("seven_day_opus", in: runtime)
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "必須モデルの適用結果の確認")
    XCTAssertEqual(launches, 1)
    XCTAssertEqual(hub.rootSession.kind, .codex)
    XCTAssertTrue(Probe.handoffs(hub).isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: prompt.path))
    guard case .switchFailed = hub.rootExhaustedStopBanner?.candidates.first?.reason else {
      return XCTFail("必須モデルの不一致が切替失敗として記録されていません。")
    }
  }

  func testDeliveredTurnSkipsReservedOpusAfterAutoModelMismatch() throws {
    try assertAutoModelMismatchHandsOff(delivered: true)
  }

  func testUndeliveredRecoverySkipsOpusOverageAfterAutoModelMismatch() throws {
    try assertAutoModelMismatchHandsOff(delivered: false)
  }

  private func assertAutoModelMismatchHandsOff(delivered: Bool) throws {
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let prompt = TestScratch.caseDir.appendingPathComponent("unexpected-opus-prompt")
    let behavior = delivered ? "quota-mismatch" : "mismatch"
    let hub = try Support.awaitMain {
      try await HarnessHub.start(
        Support.makeOptions(
          kind: .claude, model: "default",
          launcher: { kind in
            guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
            return HarnessAdapterCommand(
              executable: script, arguments: ["Opus 4.6", reset, "100", "", behavior, prompt.path])
          }))
    }
    defer { Support.shutdown(hub) }
    let world = HarnessFallbackWorld(
      chain: [Support.fake(.claude, "claude-sonnet-4-6"), Support.fake(.codex)])
    world.modelHints = HarnessQuotaModelHints(claudeDefaultDescription: "Opus 4.6")
    world.install(on: hub)
    var choices: [String] = []
    hub.onModelChoiceUpdated = { kind, choice in
      if kind == .claude { choices.append(choice.currentValue) }
    }
    if delivered {
      hub.onUsageSignal = { signal in
        if case .quotaExceeded = signal {
          world.reserved = [.init(kind: .claude, poolId: "seven_day_opus")]
        }
      }
      hub.submitHuman("!say 引き継ぎ後")
    } else {
      enterWaitWithExhaustedQuotas(hub, world)
      try FileManager.default.removeItem(at: prompt)
      world.overagePolicy = .afterPlan
      world.quotas[.claude] = HarnessFallbackFixtures.quota(
        .claude, pools: [HarnessFallbackFixtures.pool("seven_day_opus", weekly: 100)],
        overage: HarnessFallbackFixtures.overage(.claude, availability: .available))
      world.recover(.codex)
      hub.handleFallbackPolicyChange(.usage(.claude))
    }
    pumpMain(until: { hub.rootSession.pumpTask == nil }, "モデル不一致後の引き継ぎ")
    XCTAssertEqual(choices, ["default"])
    XCTAssertTrue(Probe.modelSwitches(hub).isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: prompt.path))
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
    XCTAssertEqual(Probe.deliveredCount(hub), delivered ? 1 : 2)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
    guard case .completed = Probe.outcomes(hub).last else { return XCTFail("引き継ぎ後のターンが未完了") }
  }

  func testDormantSonnetCannotResumeDeliveredTurnWithReservedDefaultOpus() throws {
    let script = try makeClaudeDefaultQuotaScript()
    let reset = iso8601String(HarnessFallbackFixtures.now.addingTimeInterval(900))
    let prompt = TestScratch.caseDir.appendingPathComponent("unexpected-resume")
    let sonnet = "claude-sonnet-4-6"
    var launches = 0
    let (hub, world) = try startHub(
      kind: .codex, chain: [Support.fake(.claude, sonnet)],
      launcher: { kind in
        guard kind == .claude else { return try await Support.fakeLauncher()(kind) }
        launches += 1
        let arguments =
          launches == 1
          ? ["Sonnet 4.6", reset, "10", "", "saved-sonnet"]
          : ["Opus 4.6", reset, "10", "", "default-only", prompt.path]
        return HarnessAdapterCommand(executable: script, arguments: arguments)
      })
    defer { Support.shutdown(hub) }
    hub.submitHuman(try Support.toolLine("Agent", ["cli": "claude", "prompt": "初回"]))
    pumpMain(until: { Probe.isWaitingRecovery(hub, "s2") }, "配信済みの子の回復待ち")
    let child = try XCTUnwrap(hub.sessionById["s2"])
    XCTAssertEqual(child.currentModel, sonnet)
    XCTAssertNotNil(child.recoveryWait?.inProgressTurn)
    try XCTUnwrap(child.connection).terminateSignalSync()
    pumpMain(until: { child.process == .none }, "子の接続終了")
    world.reserved = [HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus")]
    world.fireLatestTimer()
    pumpMain(until: { child.pumpTask == nil }, "保存モデル消失後の温存判定")
    XCTAssertEqual(launches, 2)
    XCTAssertFalse(Probe.isWaitingRecovery(hub, "s2"))
    guard case .failed(_, _, let exhausted) = Probe.outcomes(hub, "s2").last else {
      return XCTFail("温存中のモデルへの復帰が失敗として記録されていません。")
    }
    XCTAssertEqual(exhausted?.candidates.map(\.reason), [.poolReserved])
    XCTAssertEqual(child.currentModel, sonnet)
    XCTAssertNil(child.connection)
    XCTAssertFalse(FileManager.default.fileExists(atPath: prompt.path))
    XCTAssertEqual(Probe.deliveredCount(hub, "s2"), 1)
    XCTAssertEqual(
      Probe.entries(hub, "s2").filter {
        if case .connected = $0 { return true }
        return false
      }.count,
      1)
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }
}
