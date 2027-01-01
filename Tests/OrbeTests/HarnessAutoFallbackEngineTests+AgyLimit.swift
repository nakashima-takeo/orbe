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
    runtime.effectiveSettingsForWorkspace = { commands.settings(first: $0 == workspace) }
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy), Support.fake(.agy, "fake-large")])
    try runtime.configStore.setGlobalFallbackPriority(world.chain)
    let hub = try commands.open(in: runtime, workspace: workspace)
    world.installTimer(on: hub)
    let store = runtime.usageStore
    for (command, percent) in [(commands.first, 10), (commands.second, 25)] {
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
        kind: .agy, model: "fake-large",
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
    for (command, expected) in [(commands.first, [100, 10]), (commands.second, [25, 25])] {
      let pools = try XCTUnwrap(store.launchQuotas(agyCommand: command)[.agy]).pools
      XCTAssertEqual(
        ["gemini", "3p"].map { id in pools.first { $0.id == id }?.fiveHour?.usedPercent },
        expected.map(Optional.some))
    }
  }
}
