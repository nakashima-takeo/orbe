import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private func usageRuntime(
    _ provider: StubHarnessUsageProvider, hub: HarnessHub, world: HarnessFallbackWorld,
    arguments: [String] = []
  ) -> HarnessRuntime {
    HarnessUsageProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let id = hub.workspaceId
    runtime.effectiveSettingsForWorkspace = { workspace in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = workspace == id ? "a acp" : "b acp"
      return EffectiveSettings(settings)
    }
    runtime.usageStore.now = { world.now }
    let connected = Support.fakeCommand(.agy, arguments: arguments)
    provider.agyAdapters.set(["a acp": connected])
    runtime.usageStore.agyAdapterCommandProvider = {
      $0 == "a acp" ? connected : StubHarnessUsageProvider.resolveAgyAdapter($0)
    }
    hub.recoveryServices = runtime.recoveryServices(workspaceId: id)
    hub.recoveryServices.agyAdapterCommand = { connected }
    world.installTimer(on: hub)
    _ = runtime.usageStore.addChangeObserver { [weak runtime] kind in
      guard let store = runtime?.usageStore else { return }
      world.quotas[kind] =
        kind == .agy ? store.launchQuotas(agyCommand: "a acp")[.agy] : store.quota(for: kind)
    }
    return runtime
  }

  func testFailedAgyRecoveryKeepsDeliveredTurnWaitingForUnknownReset() throws {
    let log = HarnessPromptLog()
    let args = ["--add-model", "gemini-pro"] + log.launchArguments
    let (hub, world) = try startHub(
      kind: .agy, model: "gemini-pro", chain: [Support.fake(.agy, "gemini-pro")],
      launcher: Support.fakeLauncher(defaultArgs: args))
    let provider = StubHarnessUsageProvider()
    let runtime = usageRuntime(provider, hub: hub, world: world, arguments: args)
    defer {
      Support.shutdown(hub)
      runtime.finalizeForTermination()
    }
    let exhausted = HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil)
    provider.outcomes.set([.agy: .loaded(pools: [exhausted], overage: nil)])
    let workspace = hub.workspaceId
    hub.agyQuotaVerifier = { model, usage in
      await runtime.usageStore.verifyAgyQuotaExhaustion(
        forModel: model, workspaceId: workspace,
        usage: .init(
          customAdapterCommand: "a acp", adapterCommand: usage.adapterCommand,
          command: .init(executable: "a")))
    }
    hub.submitHuman("!say-json \"前半の回答です。\\n\"\n!say ⚠ Quota exceeded.")
    pumpMain(until: { Probe.isWaitingRecovery(hub) })
    XCTAssertEqual(Probe.deliveredCount(hub), 1)
    XCTAssertTrue(Probe.outcomes(hub).isEmpty)
    XCTAssertNil(hub.sessionSnapshot(id: "s1")?.recoveryWait?.earliestRecoveryAt)
    provider.outcomes.set([.agy: .failed])
    world.fireLatestTimer()
    pumpMain(until: { world.timers.count == 2 }, "回復確認の再予約")
    XCTAssertEqual(world.timers.count, 2)
    XCTAssertEqual(world.pendingTimers.count, 1)
    XCTAssertEqual(provider.calls.get().map(\.command), ["a acp", "a acp"])
    XCTAssertEqual(world.quotas[.agy]?.pools, [exhausted])
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(log.texts.count, 1)
    XCTAssertEqual(Probe.outcomes(hub).count, 0)

    provider.outcomes.set([.agy: .unavailable])
    world.fireLatestTimer()
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(log.texts.count, 2)
    XCTAssertEqual(log.texts.last, "中断した作業を続けてください。")
    XCTAssertEqual(Probe.outcomes(hub).count, 1)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
  }

  func testUndeliveredInputUsesItsOwnAgyRecoveryWhileAnotherWorkspaceUpdatesQuota() throws {
    for (caller, other) in [(10, 100), (100, 10)] {
      let args = ["--add-model", "gemini-pro"]
      let (hub, world) = try startHub(
        kind: .agy, model: "gemini-pro",
        chain: [Support.fake(.agy, "gemini-pro"), Support.fake(.codex)],
        launcher: Support.fakeLauncher(defaultArgs: args))
      let provider = StubHarnessUsageProvider()
      let runtime = usageRuntime(provider, hub: hub, world: world, arguments: args)
      let codex = AsyncGate()
      defer {
        codex.release()
        Support.shutdown(hub)
        runtime.finalizeForTermination()
      }
      let store = runtime.usageStore
      let limit = HarnessFallbackFixtures.pool("codex", fiveHour: 100, resetsIn: nil)
      func setUsage(_ percent: Int) {
        let pool = HarnessFallbackFixtures.pool("gemini", fiveHour: percent, resetsIn: nil)
        provider.outcomes.set([
          .agy: .loaded(pools: [pool], overage: nil), .codex: .loaded(pools: [limit], overage: nil),
        ])
      }
      setUsage(100)
      Support.awaitMainVoid { await hub.recoveryServices.refreshUsage([.agy]) }
      world.exhaust(.codex, resetsIn: nil)
      hub.submitHuman("!say 回復後の回答")
      pumpMain(until: { Probe.isWaitingRecovery(hub) })
      XCTAssertEqual(Probe.deliveredCount(hub), 0)
      setUsage(caller)
      provider.gates.set([codex])
      store.refresh(kinds: [.codex])
      pumpMain(until: { codex.hasEntered })
      world.fireLatestTimer()
      pumpMain(until: {
        let quota = store.launchQuotas(agyCommand: "a acp")[.agy]
        let displayed = store.displayedAgyQuota(
          command: "a acp", adapter: store.agyAdapterCommandProvider("a acp"))
        return provider.callCount == 3 && displayed?.isRefreshing != true
          && quota?.pools.first?.fiveHour?.usedPercent == caller
      })
      runtime.setCustomAdapterCommandProvider { $0 == .agy ? "b acp" : nil }
      setUsage(other)
      let second = runtime.recoveryServices(workspaceId: UUID())
      Support.awaitMainVoid { await second.refreshUsage([.agy]) }
      XCTAssertEqual(store.quota(for: .agy).pools.first?.fiveHour?.usedPercent, other)
      XCTAssertEqual(provider.calls.get().map(\.command), ["a acp", nil, "a acp", "b acp"])
      codex.release()
      pumpMain(until: { !Probe.outcomes(hub).isEmpty || !world.pendingTimers.isEmpty })
      XCTAssertEqual(Probe.isWaitingRecovery(hub), caller == 100)
      XCTAssertEqual(Probe.deliveredCount(hub), caller == 100 ? 0 : 1)
      if caller == 100 {
        XCTAssertEqual(hub.queuedHumanInputs.map(\.shown), ["!say 回復後の回答"])
      } else {
        XCTAssertEqual(Support.messages(in: hub, sessionId: "s1"), "回復後の回答")
      }
    }
  }

  private func openRegisteredAgy(
    _ runtime: HarnessRuntime, provider: StubHarnessUsageProvider, world: HarnessFallbackWorld,
    workspace: UUID
  ) throws -> HarnessHub {
    runtime.usageStore.now = { world.now }
    try runtime.configStore.setGlobalFallbackPriority(world.chain)
    let launcher = runtime.makeAdapterLauncher { runtime.effectiveSettingsForWorkspace(workspace) }
    let hub = try Support.awaitMain {
      try await runtime.hubRegistry.openNew(
        Support.makeOptions(
          workspaceId: workspace, kind: .agy, model: "gemini-pro", launcher: launcher))
    }
    world.installTimer(on: hub)
    let settings = runtime.effectiveSettingsForWorkspace(workspace)
    let otherSettings = runtime.effectiveSettingsForWorkspace(UUID())
    let connected = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
    let other = try runtime.adapterResolver.resolveCommand(for: .agy, settings: otherSettings)
    provider.agyAdapters.set([
      settings[SettingKeys.harnessAdapterCommandAgy]: connected,
      otherSettings[SettingKeys.harnessAdapterCommandAgy]: other,
    ])
    refreshAgy(100, provider: provider, services: hub.recoveryServices)
    return hub
  }

  private func refreshAgy(
    _ percent: Int, provider: StubHarnessUsageProvider, services: HarnessRecoveryServices
  ) {
    let pool = HarnessFallbackFixtures.pool("gemini", fiveHour: percent, resetsIn: nil)
    provider.outcomes.set([.agy: .loaded(pools: [pool], overage: nil)])
    Support.awaitMainVoid { await services.refreshUsage([.agy]) }
  }

  private enum RecoveryTrigger: CaseIterable {
    case timer
    case usage
    case commandChange
  }

  func testRegisteredHubDeliversOnlyWhileItsAgyCommandIsUnchanged() throws {
    let log = HarnessRequestLog()
    let first =
      "PROFILE=A '\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy --add-model gemini-pro "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    let second =
      "PROFILE=B '\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy --add-model gemini-pro"
    for trigger in RecoveryTrigger.allCases {
      log.clear()
      try checkRegisteredRecovery(trigger, first: first, second: second, log: log)
    }
  }

  private func checkRegisteredRecovery(
    _ trigger: RecoveryTrigger, first: String, second: String, log: HarnessRequestLog
  ) throws {
    let changesCommand = trigger == .commandChange
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy, "gemini-pro")])
    var command = first
    runtime.setCustomAdapterCommandProvider { $0 == .agy ? second : nil }
    runtime.effectiveSettingsForWorkspace = { id in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = id == workspace ? command : second
      return EffectiveSettings(layer)
    }
    let hub = try openRegisteredAgy(
      runtime, provider: provider, world: world, workspace: workspace)
    let recovered = recoveredInputs(of: hub)
    let input = "!say 回復後の回答"
    hub.submitHuman(input)
    pumpMain(until: { Probe.isWaitingRecovery(hub) && world.pendingTimers.count == 1 })
    refreshAgy(10, provider: provider, services: runtime.recoveryServices(workspaceId: UUID()))
    XCTAssertEqual(
      runtime.usageStore.quota(for: .agy).pools.first?.fiveHour?.usedPercent, 10)
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(Probe.deliveredCount(hub), 0)

    switch trigger {
    case .timer:
      world.fireLatestTimer()
    case .usage:
      refreshAgy(10, provider: provider, services: hub.recoveryServices)
    case .commandChange:
      command = second
      runtime.notifyFallbackPolicyChanged(.adapterConfiguration([.agy]))
      runtime.invalidateAdapterConfiguration(
        for: .agy, scope: .workspace(workspace, affectsFront: false))
    }
    pumpMain(until: { !Probe.outcomes(hub).isEmpty || !recovered.get().isEmpty })
    XCTAssertEqual(
      provider.calls.get().map(\.command),
      changesCommand ? [first, second] : [first, second, first])
    let sent = log.sent.filter { $0 == "initialize" || $0 == "session/prompt" }
    XCTAssertEqual(sent, changesCommand ? ["initialize"] : ["initialize", "session/prompt"])
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(world.pendingTimers.isEmpty)
    XCTAssertTrue(hub.queuedHumanInputs.isEmpty)
    XCTAssertEqual(Probe.deliveredCount(hub), changesCommand ? 0 : 1)
    XCTAssertEqual(Probe.outcomes(hub).count, changesCommand ? 0 : 1)
    XCTAssertEqual(recovered.get(), changesCommand ? [input] : [])
    XCTAssertEqual(
      hub.rootExhaustedStopBanner?.candidates.map(\.reason),
      changesCommand ? [.adapterUnavailable] : nil)
  }
}

extension HarnessAutoFallbackEngineTests {
  func testAgyRecoveryTimerKeepsTheBackgroundRequestDuringFrontCommandChange() throws {
    let log = HarnessPromptLog()
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let gate = AsyncGate()
    defer {
      gate.release()
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let front = UUID()
    let background = UUID()
    let command =
      "'\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy --add-model gemini-pro "
      + log.launchArguments.map(ShellWord.quoted).joined(separator: " ")
    var active = command
    runtime.setCustomAdapterCommandProvider { $0 == .agy ? active : nil }
    runtime.effectiveSettingsForWorkspace = { id in
      var settings = SettingsLayer()
      settings[SettingKeys.harnessAdapterCommandAgy] = id == front ? active : command
      return EffectiveSettings(settings)
    }
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy, "gemini-pro")])
    try runtime.configStore.setGlobalFallbackPriority(world.chain)
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: background, model: "gemini-pro")
    world.installTimer(on: hub)
    refreshAgy(100, provider: provider, services: hub.recoveryServices)
    let input = "!say 回復後の回答"
    hub.submitHuman(input)
    pumpMain(until: { !world.pendingTimers.isEmpty }, "背面の回復確認の予約")
    XCTAssertTrue(log.texts.isEmpty)
    let available = HarnessFallbackFixtures.pool("gemini", fiveHour: 10, resetsIn: nil)
    provider.outcomes.set([.agy: .loaded(pools: [available], overage: nil)])
    provider.gates.set([gate])
    world.fireLatestTimer()
    pumpMain(until: { gate.hasEntered }, "背面の回復確認の開始")
    active = "front acp"
    runtime.invalidateAdapterConfiguration(
      for: .agy,
      scope: .workspace(front, affectsFront: true, commands: .matching(command)))
    gate.release()
    pumpMain(
      until: { !Probe.outcomes(hub).isEmpty || !world.pendingTimers.isEmpty },
      "背面の配信結果または回復確認の再予約")
    XCTAssertFalse(gate.wasCancelled)
    XCTAssertEqual(log.texts.count, 1)
    XCTAssertEqual(Probe.deliveredCount(hub), 1)
    XCTAssertEqual(Probe.outcomes(hub).count, 1)
    XCTAssertTrue(world.pendingTimers.isEmpty)
  }
}
