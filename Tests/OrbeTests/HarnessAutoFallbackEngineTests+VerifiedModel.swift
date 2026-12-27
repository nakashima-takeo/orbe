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

  private func assertClaudeSelectionAfterVerification(hasSonnetCandidate: Bool) throws {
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
      return HarnessAdapterCommand(
        executable: script, arguments: ["Opus 4.6", reset, "100", "", "overage"])
    }
    world.overagePolicy = .afterPlan
    let sonnet = "claude-sonnet-4-6"
    if hasSonnetCandidate {
      world.chain.append(Support.fake(.claude, sonnet))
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
    XCTAssertEqual(launches, hasSonnetCandidate ? 2 : 1)
    let expected = hasSonnetCandidate ? sonnet : "default"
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
