import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func runtimeForLimit(
    _ command: String, provider: StubHarnessUsageProvider = StubHarnessUsageProvider()
  ) throws -> HarnessRuntime {
    provider.outcomes.set([.agy: .failed])
    HarnessUsageProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandAgy] = command
    layer[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    let settings = EffectiveSettings(layer)
    runtime.effectiveSettingsForWorkspace = { _ in settings }
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy)])
    return runtime
  }

  func testUnprobeableAgyLimitStopsUntilAnExplicitRetrySucceeds() throws {
    let log = HarnessPromptLog()
    let command =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let runtime = try runtimeForLimit(command)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let hub = try HarnessAgyConversationCommands().open(in: runtime, workspace: workspace)
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy)])
    world.installTimer(on: hub)
    let settings = runtime.effectiveSettingsForWorkspace(workspace)
    func canLaunch() -> Bool {
      let policy = runtime.fallbackPolicyContext(
        settings: settings,
        adapterStatuses: runtime.inspectAdapters(settings: settings), cwd: TestScratch.caseDir.path)
      return HarnessFallbackEvaluator.evaluate(kind: .agy, model: "fake-small", policy: policy)
        .isLaunchable
    }
    let failure = #"!prompt-error -32003 {"poolId":"gemini"}"#
    hub.submitHuman(failure)
    pumpMain(until: { !world.pendingTimers.isEmpty || !Probe.outcomes(hub).isEmpty }, "上限到達の処理完了")
    guard case .failed(_, _, let detail?) = Probe.outcomes(hub).last else {
      return XCTFail("自動で回復を確認できない候補は停止対象")
    }
    XCTAssertEqual(detail.candidates.map(\.reason), [.manualRetryRequired])
    XCTAssertTrue(world.pendingTimers.isEmpty)
    XCTAssertFalse(canLaunch())
    hub.submitHuman(failure)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    XCTAssertFalse(canLaunch())
    hub.submitHuman("!say 手動再送")
    Support.waitForOutcomes(in: hub, atLeast: 3)
    XCTAssertEqual(log.texts, [failure, failure, "!say 手動再送"])
    XCTAssertTrue(canLaunch())
  }

  func testUnprobeableAgyChildReportsFailureWithoutARecoveryTimer() throws {
    try checkChildLimit(#"{"poolId":"gemini"}"#)
  }

  func testUnidentifiedUnprobeableAgyChildStopsWithoutResending() throws {
    try checkChildLimit("{}")
  }

  private func checkChildLimit(_ detail: String) throws {
    let command = "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy"
    let runtime = try runtimeForLimit(command)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), kind: .codex)
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy)])
    world.installTimer(on: hub)
    hub.submitHuman(
      try Support.toolLine(
        "Agent",
        [
          "cli": "agy", "model": "fake-small",
          "prompt": "!prompt-error -32003 " + detail,
        ]))
    pumpMain(
      until: {
        !world.pendingTimers.isEmpty
          || Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }
            .contains { $0.kind == .childFailed }
      }, "子の上限判定")
    XCTAssertTrue(world.pendingTimers.isEmpty)
    XCTAssertEqual(Support.deliveredItems(in: hub, sessionId: "s2").count, 1)
    let policy = runtime.fallbackLaunchContext(workspaceId: hub.workspaceId).policy
    XCTAssertTrue(
      HarnessFallbackEvaluator.evaluate(kind: .agy, model: "claude-sonnet", policy: policy)
        .isLaunchable)
    XCTAssertEqual(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }
        .filter { $0.kind == .childFailed }.count, 1)
  }

  func testTemporaryAgyQueryFailureKeepsRecoveryWaitForAnUndatedLimit() throws {
    let command = HarnessAgyConversationCommands().first
    let runtime = try runtimeForLimit(command)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let hub = try HarnessAgyConversationCommands().open(in: runtime, workspace: UUID())
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy)])
    world.installTimer(on: hub)
    hub.submitHuman(#"!prompt-error -32003 {"poolId":"gemini"}"#)
    pumpMain(until: { !world.pendingTimers.isEmpty || !Probe.outcomes(hub).isEmpty })
    guard !world.pendingTimers.isEmpty else { return XCTFail("再確認の予約") }
    world.fireLatestTimer()
    pumpMain(until: { world.timers.count == 2 || !Probe.outcomes(hub).isEmpty })
    XCTAssertEqual(world.pendingTimers.count, 1)
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(Probe.deliveredCount(hub), 1)
  }
}

extension HarnessAutoFallbackEngineTests {
  func testStoppedAgyConversationAcceptsOnlyInputSubmittedAfterTheLimitByTheTabOwner() throws {
    for origin in [HarnessConversationOrigin.manual, .job] {
      let log = HarnessPromptLog(name: "queued-\(origin)")
      let command =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy "
        + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
      let runtime = try runtimeForLimit(command)
      let gate = TestScratch.caseDir.appendingPathComponent("turn-\(origin)")
      defer {
        try? Data().write(to: gate)
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      let settings = runtime.effectiveSettingsForWorkspace(UUID())
      let hub = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            kind: .agy, model: "fake-small", origin: origin,
            launcher: runtime.makeAdapterLauncher { settings }, owner: .tab))
      }
      let first = "!await-file \(gate.path)\n" + #"!prompt-error -32003 {"poolId":"gemini"}"#
      var restored: [String] = []
      let observer = hub.addObserver { event in
        if case .recoveredInput(let items) = event { restored += items.map(\.text) }
      }
      defer { hub.removeObserver(observer) }
      hub.submitHuman(first)
      pumpMain(until: { log.texts.count == 1 }, "初回入力の受信")
      hub.submitHuman("!say 予約")
      try Data().write(to: gate)
      pumpMain(until: { restored.count == 1 || Probe.outcomes(hub).count == 2 }, "予約入力の処理")
      XCTAssertEqual(restored, ["!say 予約"])
      XCTAssertEqual(log.texts, [first])
      hub.submitHuman("!say 再送")
      pumpMain(until: { Probe.outcomes(hub).count >= 2 || restored.count == 2 }, "手動再送の処理")
      XCTAssertEqual(log.texts, [first, "!say 再送"])
    }
  }

  func testAgyRetryClearsOnlyTheOriginalUndatedPeriodOnTheCompletedFamily() throws {
    for (weeklyFirst, updated, end) in [
      (false, false, "gemini-flash"), (true, false, "gemini-flash"),
      (false, true, "gemini-flash"), (false, false, "claude-sonnet-4"),
    ] {
      let gate = TestScratch.caseDir.appendingPathComponent(UUID().uuidString)
      let log = HarnessPromptLog(name: gate.lastPathComponent + "-log")
      let command =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy "
        + "--add-model gemini-pro --add-model gemini-flash --add-model claude-sonnet-4 "
        + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
      let runtime = try runtimeForLimit(command)
      defer {
        try? Data().write(to: gate)
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
      let workspace = UUID()
      let settings = runtime.effectiveSettingsForWorkspace(workspace)
      let hub = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            workspaceId: workspace, kind: .agy, model: "gemini-pro",
            launcher: runtime.makeAdapterLauncher { settings }))
      }
      let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
        .inDirectory(hub.cwd)
      let store = runtime.usageStore
      var now = Date(timeIntervalSince1970: 1_800_000_000)
      store.now = { now }
      func notify(_ weekly: Bool) {
        store.handleSignal(
          .quotaExceeded(
            kind: .agy, model: "gemini-pro", sessionModelHints: nil,
            detail: .init(
              poolId: "gemini", meterId: weekly ? "secondary" : "primary",
              resetsAt: weekly ? now + 60 : nil, rateLimit: nil, source: .acpError),
            agyAdapterCommand: adapter))
      }
      hub.submitHuman(#"!prompt-error -32003 {"poolId":"gemini","meterId":"primary"}"#)
      Support.waitForOutcomes(in: hub, atLeast: 1)
      notify(true)
      if weeklyFirst { notify(false) }
      now += 61
      if weeklyFirst {
        hub.submitHuman("!say 未送信")
        pumpMain(until: { hub.rootExhaustedStopBanner != nil }, "更新後の上限による停止")
        XCTAssertEqual(log.texts.count, 1)
      }
      hub.submitHuman("!await-file \(gate.path)\n!config-update \(end)\n!say 再送")
      pumpMain(until: { log.texts.count == 2 }, "手動再送の受信")
      if updated { notify(false) }
      try Data().write(to: gate)
      Support.waitForOutcomes(in: hub, atLeast: 2)
      XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.model, end)
      let summary = store.agyQuota(for: adapter)?.exhaustionSummary(
        forModel: "gemini-pro", hints: .empty, at: now)
      XCTAssertEqual(summary?.isExhausted, updated || end == "claude-sonnet-4")
    }
  }
}
