import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessAutoFallbackEngineTests {
  private func runtimeForLimit(_ command: String) throws -> HarnessRuntime {
    let provider = StubHarnessUsageProvider()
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
          "prompt": #"!prompt-error -32003 {"poolId":"gemini"}"#,
        ]))
    pumpMain(
      until: {
        !world.pendingTimers.isEmpty
          || Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }
            .contains { $0.kind == .childFailed }
      }, "子の上限判定")
    XCTAssertTrue(world.pendingTimers.isEmpty)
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
