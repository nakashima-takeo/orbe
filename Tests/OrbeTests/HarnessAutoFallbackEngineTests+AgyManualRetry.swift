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
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let runtime = try runtimeForLimit(command)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
    let workspace = UUID()
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: workspace, model: "gemini-pro")
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy, "gemini-pro")])
    world.installTimer(on: hub)
    let settings = runtime.effectiveSettingsForWorkspace(workspace)
    func canLaunch() -> Bool {
      let policy = runtime.fallbackPolicyContext(
        settings: settings,
        adapterStatuses: runtime.inspectAdapters(settings: settings), cwd: TestScratch.caseDir.path)
      return HarnessFallbackEvaluator.evaluate(kind: .agy, model: "gemini-pro", policy: policy)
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
    try checkChildLimit(#"{"poolId":"gemini"}"#, model: "gemini-pro", usesSharedStore: true)
  }

  func testUnidentifiedUnprobeableAgyChildStopsWithoutResending() throws {
    try checkChildLimit("{}", model: "fake-small", usesSharedStore: false)
  }

  private func checkChildLimit(_ detail: String, model: String, usesSharedStore: Bool) throws {
    let extra = usesSharedStore ? " --add-model \(model)" : ""
    let command = "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy" + extra
    let runtime = try runtimeForLimit(command)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy, model)]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), kind: .codex)
    let world = HarnessFallbackWorld(chain: chain)
    world.installTimer(on: hub)
    hub.submitHuman(
      try Support.toolLine(
        "Agent",
        [
          "cli": "agy", "model": model,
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
    let policy = runtime.fallbackLaunchContext(workspaceId: hub.workspaceId, preferredHub: hub)
      .policy
    let eval = HarnessFallbackEvaluator.evaluate(kind: .agy, model: model, policy: policy)
    XCTAssertEqual(eval.isLaunchable, !usesSharedStore)
    XCTAssertEqual(eval.requiresManualRetry, usesSharedStore)
    XCTAssertTrue(
      HarnessFallbackEvaluator.evaluate(kind: .agy, model: "claude-sonnet", policy: policy)
        .isLaunchable)
    XCTAssertEqual(
      Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }
        .filter { $0.kind == .childFailed }.count, 1)
  }

  func testTemporaryAgyQueryFailureKeepsRecoveryWaitForAnUndatedLimit() throws {
    let command = HarnessAgyConversationCommands().first + " --add-model gemini-pro"
    let runtime = try runtimeForLimit(command)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy, "gemini-pro")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), model: "gemini-pro")
    let world = HarnessFallbackWorld(chain: chain)
    world.installTimer(on: hub)
    hub.submitHuman(#"!prompt-error -32003 {"poolId":"gemini"}"#)
    pumpMain(until: { !world.pendingTimers.isEmpty || !Probe.outcomes(hub).isEmpty })
    guard !world.pendingTimers.isEmpty else { return XCTFail("再確認の予約") }
    let policy = runtime.fallbackLaunchContext(workspaceId: hub.workspaceId).policy
    let eval = HarnessFallbackEvaluator.evaluate(kind: .agy, model: "gemini-pro", policy: policy)
    XCTAssertFalse(eval.isLaunchable)
    XCTAssertFalse(eval.requiresManualRetry)
    XCTAssertTrue(hub.rootSession.recoveryWait?.inProgressTurn?.unidentifiedLimits.isEmpty == true)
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
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro "
        + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
      let runtime = try runtimeForLimit(command)
      let gate = TestScratch.caseDir.appendingPathComponent("turn-\(origin)")
      defer {
        try? Data().write(to: gate)
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
      let settings = runtime.effectiveSettingsForWorkspace(UUID())
      let hub = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            kind: .agy, model: "gemini-pro", origin: origin,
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
      let exhaustedEntries = hub.entries(forSession: "s1").filter {
        if case .fallbackExhausted = $0 { return true }
        return false
      }
      XCTAssertTrue(exhaustedEntries.isEmpty, "配信済み停止で未配信の二重停止履歴を残さない")
      XCTAssertEqual(Probe.outcomes(hub).count, 1)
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

  func testJobOwnerCannotTriggerManualRetryAfterUnprobeableAgyStop() throws {
    let log = HarnessPromptLog()
    let command =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let runtime = try runtimeForLimit(command)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try runtime.configStore.setGlobalFallbackPriority([Support.fake(.agy, "gemini-pro")])
    let settings = runtime.effectiveSettingsForWorkspace(UUID())
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          kind: .agy, model: "gemini-pro", origin: .job,
          launcher: runtime.makeAdapterLauncher { settings }, owner: .job))
    }
    var recovered: [String] = []
    let observer = hub.addObserver { event in
      if case .recoveredInput(let items) = event { recovered += items.map(\.text) }
    }
    defer { hub.removeObserver(observer) }
    let failure = #"!prompt-error -32003 {"poolId":"gemini"}"#
    hub.submitHuman(failure)
    Support.waitForOutcomes(in: hub, atLeast: 1)

    hub.submitHuman("!say 再送")
    pumpMain(until: { recovered.count == 1 || log.texts.count == 2 }, "ジョブ所有者の入力処理")
    XCTAssertEqual(recovered, ["!say 再送"])
    XCTAssertEqual(log.texts, [failure])
  }

  func testStoppedAgyOutsidePriorityChainAndWithEmptyChainAllowsManualRetry() throws {
    for chain in [[Support.fake(.codex)], []] {
      let log = HarnessPromptLog(name: "outside-\(chain.count)")
      let command =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro "
        + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
      let runtime = try runtimeForLimit(command)
      defer {
        Support.shutdownAll(runtime.hubRegistry)
        runtime.finalizeForTermination()
      }
      try runtime.configStore.setGlobalFallbackPriority(chain)
      if !chain.isEmpty {
        try runtime.configStore.setPoolReserved(true, kind: .codex, poolId: "codex")
      }
      let workspace = UUID()
      let settings = runtime.effectiveSettingsForWorkspace(workspace)
      let hub = try Support.awaitMain {
        try await runtime.hubRegistry.openNew(
          Support.makeOptions(
            workspaceId: workspace, kind: .agy, model: "gemini-pro",
            launcher: runtime.makeAdapterLauncher { settings }))
      }
      let failure = #"!prompt-error -32003 {"poolId":"gemini"}"#
      hub.submitHuman(failure)
      Support.waitForOutcomes(in: hub, atLeast: 1)
      hub.submitHuman("!say 手動再試行")
      Support.waitForOutcomes(in: hub, atLeast: 2)
      XCTAssertEqual(log.texts, [failure, "!say 手動再試行"])
      let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
        .inDirectory(hub.cwd)
      let summary = runtime.usageStore.agyQuota(for: adapter)?.exhaustionSummary(
        forModel: "gemini-pro", hints: .empty)
      XCTAssertEqual(summary?.isExhausted ?? false, false)
    }
  }

  private func pushCoexistingWeeklyLimit(
    on runtime: HarnessRuntime, adapter: HarnessAdapterCommand, resetsAt: Date
  ) {
    runtime.usageStore.handleSignal(
      .quotaExceeded(
        kind: .agy, model: "gemini-pro", sessionModelHints: nil,
        detail: .init(
          poolId: "gemini", meterId: "secondary", resetsAt: resetsAt, rateLimit: nil,
          source: .acpError),
        agyAdapterCommand: adapter))
  }

  func testCoexistingDatedAndUndatedAgyLimitsWaitThenStopAndPreserveSeparatePeriod() throws {
    let firstGate = TestScratch.caseDir.appendingPathComponent("coexist-1-\(UUID().uuidString)")
    let retryGate = TestScratch.caseDir.appendingPathComponent("coexist-2-\(UUID().uuidString)")
    let log = HarnessPromptLog()
    let command =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style agy --add-model gemini-pro "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let runtime = try runtimeForLimit(command)
    defer {
      try? Data().write(to: firstGate)
      try? Data().write(to: retryGate)
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let chain = [Support.fake(.agy, "gemini-pro")]
    try runtime.configStore.setGlobalFallbackPriority(chain)
    let world = HarnessFallbackWorld(chain: chain)
    runtime.usageStore.now = { world.now }
    let settings = runtime.effectiveSettingsForWorkspace(UUID())
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: UUID(), kind: .agy, model: "gemini-pro",
          launcher: runtime.makeAdapterLauncher { settings }))
    }
    world.installTimer(on: hub)
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
      .inDirectory(hub.cwd)

    hub.submitHuman(
      "!await-file \(firstGate.path)\n"
        + #"!prompt-error -32003 {"poolId":"gemini","meterId":"primary"}"#)
    pumpMain(until: { log.texts.count == 1 }, "初回送信の受信")
    pushCoexistingWeeklyLimit(on: runtime, adapter: adapter, resetsAt: world.now + 60)
    try Data().write(to: firstGate)
    pumpMain(until: { world.pendingTimers.count == 1 }, "並存する期限あり上限の回復待ち")
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(world.pendingTimers.first?.fireAt, world.now + 65)
    let coexistingPool = try XCTUnwrap(runtime.usageStore.agyQuota(for: adapter)?.pools.first)
    XCTAssertNotNil(coexistingPool.fiveHour?.manualRetrySerial)
    XCTAssertEqual(coexistingPool.weekly?.resetsAt, world.now + 60)

    world.now += 65
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    guard case .failed(_, _, let detail?) = Probe.outcomes(hub).last else {
      return XCTFail("期限経過後は再送せず手動再試行必須で停止するべき")
    }
    XCTAssertEqual(detail.candidates.map(\.reason), [.manualRetryRequired])
    XCTAssertEqual(log.texts.count, 1)
    XCTAssertTrue(world.pendingTimers.isEmpty)

    hub.submitHuman("!await-file \(retryGate.path)\n!say 手動再試行")
    pumpMain(until: { log.texts.count == 2 }, "手動再試行の配信")
    pushCoexistingWeeklyLimit(on: runtime, adapter: adapter, resetsAt: world.now + 300)
    try Data().write(to: retryGate)
    Support.waitForOutcomes(in: hub, atLeast: 2)
    let pool = try XCTUnwrap(runtime.usageStore.agyQuota(for: adapter)?.pools.first)
    XCTAssertNil(pool.fiveHour)
    XCTAssertEqual(pool.weekly?.isExhausted, true)
    XCTAssertEqual(pool.weekly?.resetsAt, world.now + 300)
  }
}
