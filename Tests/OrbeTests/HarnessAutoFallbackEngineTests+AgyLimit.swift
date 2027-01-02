import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  func testAgyPoolErrorBlocksTheSamePoolForSwitchAndNextLaunchOnlyOnItsCommand() throws {
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let other = UUID()
    let commands = HarnessAgyConversationCommands()
    let first = commands.first + " --add-model gemini-pro --add-model gemini-flash"
    let second = commands.second + " --add-model gemini-pro --add-model gemini-flash"
    runtime.effectiveSettingsForWorkspace = { id in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = id == workspace ? first : second
      return EffectiveSettings(layer)
    }
    let world = HarnessFallbackWorld(chain: [
      Support.fake(.agy, "gemini-pro"), Support.fake(.agy, "gemini-flash"),
    ])
    try runtime.configStore.setGlobalFallbackPriority(world.chain)
    let hub = try commands.open(in: runtime, workspace: workspace, model: "gemini-pro")
    world.installTimer(on: hub)
    let store = runtime.usageStore
    for (command, percent) in [(first, 10), (second, 25)] {
      let pools = ["gemini", "3p"].map {
        HarnessFallbackFixtures.pool($0, fiveHour: percent, resetsIn: nil)
      }
      provider.outcomes.set([.agy: .loaded(pools: pools, overage: nil)])
      Support.awaitMainVoid {
        await store.refresh(kinds: [.agy], customAdapterCommands: [.agy: command]).value
      }
    }
    var changes: [HarnessFallbackPolicyChangeReason] = []
    runtime.onFallbackPolicyChanged = { changes.append($0) }
    func canLaunch(in id: UUID) -> Bool {
      HarnessFallbackEvaluator.evaluate(
        kind: .agy, model: "gemini-flash",
        policy: runtime.fallbackLaunchContext(workspaceId: id).policy
      ).isLaunchable
    }
    XCTAssertTrue(canLaunch(in: workspace))
    hub.submitHuman(#"!prompt-error -32003 {"poolId":"gemini"}"#)
    pumpMain(
      until: { !world.pendingTimers.isEmpty || !Probe.outcomes(hub).isEmpty },
      "上限到達後の再確認の予約またはターンの終了")
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertTrue(Probe.modelSwitches(hub).isEmpty)
    XCTAssertFalse(canLaunch(in: workspace))
    XCTAssertTrue(canLaunch(in: other))
    XCTAssertEqual(changes, [.usage(.agy)])
    for (command, expected) in [(first, [100, 10]), (second, [25, 25])] {
      let pools = try XCTUnwrap(store.launchQuotas(agyCommand: command)[.agy]).pools
      XCTAssertEqual(
        ["gemini", "3p"].map { id in pools.first { $0.id == id }?.fiveHour?.usedPercent },
        expected.map(Optional.some))
    }
  }
}

extension HarnessAutoFallbackEngineTests {
  private func makeAgyCommand(relative: Bool, root: URL, other: URL, log: HarnessPromptLog) throws
    -> String
  {
    for dir in [root, other] {
      try HarnessAdapterTestSupport.makeExecutable(
        in: dir.appendingPathComponent("bin"), name: "agy",
        body: "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style agy "
          + "--add-model gemini-pro --add-model gemini-flash "
          + log.launchArguments.map(ShellWord.quoted).joined(separator: " ") + "\n")
    }
    return
      relative
      ? "./bin/agy acp"
      : #"\#(ShellWord.quoted(root.path))/bin/agy acp --gemini-dir "$PWD/.gemini""#
  }

  func testRelativeAgyLimitAffectsOnlyItsWorkingDirectoryUntilRecovery() throws {
    HarnessUsageProviderFactory.makeOverride = {
      HarnessStandaloneUsageProvider(
        adapterResolver: HarnessAdapterResolver(),
        pathProvider: { ShellPATH.shared.value(wait: .settled) }, timeout: 5)
    }
    try checkRecovery(relative: true)
    try checkRecovery(relative: false)
  }

  private func checkRecovery(relative: Bool) throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let root = TestScratch.caseDir
    let other = root.appendingPathComponent("other")
    let log = HarnessPromptLog(name: "limit-\(relative)")
    let custom = try makeAgyCommand(relative: relative, root: root, other: other, log: log)
    var layer = SettingsLayer()
    layer[SettingKeys.harnessAdapterCommandAgy] = custom
    let settings = EffectiveSettings(layer)
    runtime.effectiveSettingsForWorkspace = { _ in settings }
    let world = HarnessFallbackWorld(chain: [
      Support.fake(.agy, "gemini-pro"), Support.fake(.agy, "gemini-flash"),
    ])
    let store = runtime.usageStore
    store.now = { world.now }
    try runtime.configStore.setGlobalFallbackPriority(world.chain)
    let hub = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: UUID(), model: "gemini-pro")
    world.installTimer(on: hub)
    let reset = world.now + 120
    let timestamp = ISO8601DateFormatter().string(from: reset)
    hub.submitHuman(
      "!say 開始\n" + #"!prompt-error -32003 {"poolId":"gemini","resetsAt":"\#(timestamp)"}"#)
    pumpMain(until: { !world.pendingTimers.isEmpty || !Probe.outcomes(hub).isEmpty }, "上限の判定")
    XCTAssertTrue(Probe.isWaitingRecovery(hub))
    XCTAssertEqual(log.texts.count, 1)
    for folder in [root, other] {
      let policy = runtime.fallbackPolicyContext(
        settings: settings, adapterStatuses: runtime.inspectAdapters(settings: settings),
        cwd: folder.path)
      let candidate = HarnessFallbackEvaluator.evaluate(
        kind: .agy, model: "gemini-flash", policy: policy)
      XCTAssertEqual(candidate.isLaunchable, folder == other)
    }
    for manual in [false, true] {
      Support.awaitMainVoid {
        await store.refresh(
          kinds: [.agy], isManual: manual, customAdapterCommands: [.agy: custom]
        ).value
      }
      XCTAssertTrue(Probe.isWaitingRecovery(hub))
      XCTAssertEqual(log.texts.count, 1)
    }
    let quota = try XCTUnwrap(store.launchQuotas(agyCommand: custom, cwd: root.path)[.agy])
    XCTAssertEqual(quota.pools.first?.fiveHour?.resetsAt, reset)
    world.now = reset + 1
    Support.awaitMainVoid {
      await store.refresh(kinds: [.agy], isManual: true, customAdapterCommands: [.agy: custom])
        .value
    }
    Support.waitForOutcomes(in: hub, atLeast: 1)
    XCTAssertEqual(log.texts.count, 2)
    XCTAssertFalse(Probe.isWaitingRecovery(hub))
  }
}
