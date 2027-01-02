import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private static let warning = "!say-json \"前半の回答です。\\n\"\n!say ⚠ Quota exceeded."

  func testReturningToAgyAfterCodexUsesTheNewConnectionsQuota() throws {
    let external = "claude-sonnet-4"
    let log = HarnessPromptLog()
    let launch = Support.fakeLauncher(defaultArgs: log.launchArguments)
    let targetLog = HarnessPromptLog(name: "target.jsonl")
    let other = Support.fakeLauncher(
      defaultArgs: targetLog.launchArguments + ["--add-model", external])
    let target = try Support.awaitMain { try await other(.agy) }
    for percent in [100, 10] {
      let sent = log.texts.count
      let targetSent = targetLog.texts.count
      let gate = TestScratch.caseDir.appendingPathComponent("codex-\(percent)")
      try Data().write(to: gate)
      var current = try Support.awaitMain { try await launch(.agy) }
      let (hub, world) = try startHub(
        kind: .agy,
        chain: [Support.fake(.codex), Support.fake(.agy), Support.fake(.agy, external)],
        launcher: { kind in kind == .agy ? current : try await launch(kind) })
      defer {
        try? Data().write(to: gate)
        Support.shutdown(hub)
      }
      hub.recoveryServices.agyAdapterCommand = { current }
      hub.agyQuotaVerifier = { _, usage in
        guard usage.adapterCommand != target else { return .notExhausted }
        try? FileManager.default.removeItem(at: gate)
        return HarnessFallbackFixtures.verifiedAgyExhaustion(
          HarnessFallbackFixtures.pool("gemini", fiveHour: 100),
          other: [HarnessFallbackFixtures.pool("3p", fiveHour: 10)])
      }
      hub.submitHuman(
        "!await-file \(gate.path)\n!prompt-error-on codex/fake-small -32003 {}\n" + Self.warning)
      pumpMain(until: { log.texts.count == sent + 2 }, "Codex への配信")
      XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, .codex)
      current = target
      world.quotas[.agy] = HarnessFallbackFixtures.quota(
        .agy,
        pools: [
          HarnessFallbackFixtures.pool("gemini", fiveHour: 10),
          HarnessFallbackFixtures.pool("3p", fiveHour: percent),
        ])
      try Data().write(to: gate)
      pumpMain(
        until: { !Probe.outcomes(hub).isEmpty || !world.pendingTimers.isEmpty }, "Codex の上限到達後の判定")

      let resumes = percent == 10
      XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), resumes ? [.codex, .agy] : [.codex])
      XCTAssertEqual(log.texts.count - sent, 2)
      XCTAssertEqual(targetLog.texts.count - targetSent, resumes ? 1 : 0)
      XCTAssertEqual(Probe.isWaitingRecovery(hub), !resumes)
      XCTAssertEqual(Probe.outcomes(hub).count, resumes ? 1 : 0)
      if resumes {
        XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.model, external)
        guard case .completed = Probe.outcomes(hub).last else { return XCTFail("ターンの完了") }
      }
    }
  }

  func testDeliveredAgyTurnWaitsOnlyForOtherRecoverableCandidatesWhenTheTargetChanges() throws {
    for warning in [false, true] {
      for otherCanRecover in [false, true] {
        try checkDeliveredAgyTurn(warning: warning, otherCanRecover: otherCanRecover)
      }
    }
  }

  private func checkDeliveredAgyTurn(warning: Bool, otherCanRecover: Bool) throws {
    let log = HarnessPromptLog()
    let sent = log.texts.count
    let gate = TestScratch.caseDir.appendingPathComponent("agy-\(warning)-\(otherCanRecover)")
    let chain = [Support.fake(.agy)] + (otherCanRecover ? [Support.fake(.codex)] : [])
    let (hub, world) = try startHub(
      kind: .agy, chain: chain, launcher: Support.fakeLauncher(defaultArgs: log.launchArguments))
    defer {
      try? Data().write(to: gate)
      Support.shutdown(hub)
    }
    let agy = HarnessAgyConnectionWorld(
      connected: Support.fakeCommand(.agy, arguments: log.launchArguments), world: world)
    agy.install(on: hub)
    hub.agyQuotaVerifier = { _, _ in
      HarnessFallbackFixtures.verifiedAgyExhaustion(
        HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil))
    }
    world.exhaust(.codex, resetsIn: nil)
    let failure = warning ? Self.warning : "!prompt-error-on agy/fake-small -32003 {}"
    hub.submitHuman("!await-file \(gate.path)\n" + failure)
    pumpMain(until: { log.texts.count == sent + 1 }, "agy への配信")
    agy.changeCommand()
    agy.load(10)
    try Data().write(to: gate)
    pumpMain(until: { !Probe.outcomes(hub).isEmpty || !world.pendingTimers.isEmpty }, "上限到達後の判定")

    XCTAssertEqual(Probe.deliveredCount(hub), 1)
    XCTAssertEqual(log.texts.count - sent, 1)
    XCTAssertEqual(Probe.isWaitingRecovery(hub), otherCanRecover)
    XCTAssertEqual(world.timers.count, otherCanRecover ? 1 : 0)
    let logs = Probe.exhaustedLogs(hub)
    XCTAssertEqual(logs.map(\.mode), otherCanRecover ? [.waitingRecovery] : [])
    guard otherCanRecover else {
      XCTAssertEqual(Probe.outcomes(hub).count, 1)
      guard case .failed(_, _, let detail?) = Probe.outcomes(hub).first else {
        return XCTFail("上限到達による失敗")
      }
      XCTAssertEqual(detail.candidates.map(\.reason), [.adapterUnavailable])
      return
    }
    XCTAssertEqual(Probe.outcomes(hub).count, 0)
    XCTAssertEqual(
      logs.first?.detail.candidates.map(\.reason),
      [.adapterUnavailable, .quotaExhausted(poolLabel: "5h", resetAtMs: nil)])
    world.recover(.codex)
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
    XCTAssertEqual(log.texts.count - sent, 2)
  }
}

extension HarnessAutoFallbackEngineTests {
  func testVerifiedAgyQuotaIncludesTheNextACPErrorBeforeSwitchingModels() throws {
    let agy = HarnessRequestLog()
    let codex = HarnessPromptLog()
    let first = "claude-sonnet-4"
    let second = "gpt-5"
    let (hub, _) = try startHub(
      kind: .agy,
      chain: [Support.fake(.agy, first), Support.fake(.agy, second), Support.fake(.codex)],
      launcher: Support.fakeLauncher(argsByKind: [
        .agy: agy.launchArguments + ["--add-model", first, "--add-model", second],
        .codex: codex.launchArguments,
      ]))
    defer { Support.shutdown(hub) }
    hub.agyQuotaVerifier = { model, _ in
      guard model == "fake-small" else { return .notExhausted }
      return HarnessFallbackFixtures.verifiedAgyExhaustion(
        HarnessFallbackFixtures.pool("gemini", fiveHour: 100),
        other: [HarnessFallbackFixtures.pool("3p", fiveHour: 10)])
    }
    hub.submitHuman(
      #"!prompt-error-on agy/\#(first) -32003 {"poolId":"3p"}"# + "\n!say ⚠ Quota exceeded.")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(Probe.modelSwitches(hub).map(\.current), [first])
    XCTAssertEqual(agy.sent.filter { $0 == "session/prompt" }.count, 2)
    XCTAssertEqual(Probe.handoffs(hub).map(\.toKind), [.codex])
    XCTAssertEqual(codex.texts.count, 1)
  }

  func testDeliveredModelSwitchUsesTheConnectedAgyQuotaAfterConfigurationChanges() throws {
    for exhausted in [true, false] {
      let provider = StubHarnessUsageProvider()
      HarnessUsageProviderFactory.makeOverride = { provider }
      let runtime = HarnessRuntime.open(for: .absentOrEmpty)
      let workspace = UUID()
      let gate = TestScratch.caseDir.appendingPathComponent("release-\(exhausted)")
      defer {
        try? Data().write(to: gate)
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      let log = HarnessPromptLog(name: "original-\(exhausted)")
      let other = HarnessPromptLog(name: "replacement-\(exhausted)")
      let fallback = HarnessPromptLog(name: "fallback-\(exhausted)")
      let command =
        "'\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy --add-model gemini-pro --add-model gemini-flash "
      let first = command + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
      let second = command + other.launchArguments.map(ShellWord.quoted).joined(separator: " ")
      var current = first
      runtime.effectiveSettingsForWorkspace = { _ in
        var layer = SettingsLayer()
        layer[SettingKeys.harnessAdapterCommandAgy] = current
        layer[SettingKeys.harnessAdapterCommandCodex] =
          "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex "
          + fallback.launchArguments.map(ShellWord.quoted).joined(separator: " ")
        return EffectiveSettings(layer)
      }
      try runtime.configStore.setGlobalFallbackPriority([
        Support.fake(.agy, "gemini-flash"), Support.fake(.codex),
      ])
      let hub = try HarnessAgyConversationCommands().open(
        in: runtime, workspace: workspace, model: "gemini-pro")
      let pool = exhausted ? "gemini" : "3p"
      hub.submitHuman(
        "!await-file \(gate.path)\n"
          + #"!prompt-error-on agy/gemini-pro -32003 {"poolId":"\#(pool)"}"#)
      pumpMain(until: { log.texts.count == 1 }, "設定変更前の配信")
      current = second
      for (target, used) in [(first, 10), (second, exhausted ? 10 : 100)] {
        HarnessFallbackFixtures.load(
          agyUsage: used, of: target, from: provider, into: runtime.usageStore)
      }
      try Data().write(to: gate)
      Support.waitForOutcomes(in: hub, atLeast: 1)
      XCTAssertEqual(log.texts.count, exhausted ? 1 : 2)
      XCTAssertEqual(other.texts.count, 0)
      XCTAssertEqual(fallback.texts.count, exhausted ? 1 : 0)
      XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, exhausted ? .codex : .agy)
      XCTAssertEqual(Probe.modelSwitches(hub).map(\.current), exhausted ? [] : ["gemini-flash"])
    }
  }
}
