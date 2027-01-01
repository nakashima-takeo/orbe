import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessUsageEngineTests {
  private typealias DisplaySupport = HarnessEngineTestSupport

  func testUsageFollowsTheDisplayedAgyChildDuringAnotherCommandsVerificationAndManualRefresh()
    throws
  {
    try withDisplayedChild(.agy, model: "fake-small") { runtime, provider, stream, workspace in
      let store = runtime.usageStore
      let commands = HarnessAgyConversationCommands()
      let target = stream.usageTarget
      let popover = HarnessUsagePopoverModel(workspaceId: workspace, tabId: 1, target: target)
      func result(_ percent: Int) {
        provider.outcomes.set([
          .agy: .loaded(
            pools: [
              HarnessFallbackFixtures.pool("gemini", fiveHour: percent, resetsIn: nil)
            ], overage: nil)
        ])
      }
      let gate = AsyncGate()
      defer { gate.release() }
      provider.gates.set([gate])
      result(10)
      let pending = store.refresh(kinds: [.agy], customAdapterCommands: [.agy: commands.first])
      pumpMain(until: { gate.hasEntered })
      XCTAssertEqual(target.quotas[.agy]?.state, .loading)
      stream.inspectSession("s1")
      XCTAssertNil(target.quotas[.agy])
      stream.inspectSession("s2")
      gate.release()
      DisplaySupport.awaitMainVoid {
        await pending.value
      }
      XCTAssertEqual(target.quotas[.agy]?.pools.first?.fiveHour?.usedPercent, 10)
      let adapter = try runtime.adapterResolver.resolveCommand(
        for: .agy, settings: commands.settings(first: false))
      let usage = try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: adapter))
      for percent in [100, 20] {
        result(percent)
        DisplaySupport.awaitMainVoid {
          _ = await store.verifyAgyQuotaExhaustion(
            forModel: "gemini-x", workspaceId: workspace, usage: usage)
        }
        XCTAssertEqual(popover.target.quotas[.agy]?.pools.first?.fiveHour?.usedPercent, 10)
      }
      result(52)
      provider.calls.set([])
      popover.refresh()
      pumpMain(until: {
        store.canRefreshManually && provider.calls.get().contains { $0.kind == .agy }
      })
      XCTAssertEqual(
        provider.calls.get().filter { $0.kind == .agy }.map(\.command), [commands.first])
      XCTAssertEqual(target.quotas[.agy]?.pools.first?.fiveHour?.usedPercent, 52)
      stream.inspectSession("s1")
      XCTAssertEqual(target.quotas[.agy]?.pools.first?.fiveHour?.usedPercent, 20)
    }
  }

  func testUsageFollowsTheDisplayedClaudeChildAfterTheConfiguredDefaultChanges() throws {
    try withDisplayedChild(.claude, model: "default") { _, _, stream, _ in
      let state = stream.usageTarget.readState()
      XCTAssertEqual(state.activeKind, .claude)
      XCTAssertEqual(state.activeModel, "default")
      XCTAssertEqual(state.modelHints, .init(claudeDefaultDescription: "Sonnet"))
    }
  }

  private func withDisplayedChild(
    _ kind: HarnessAgentKind, model: String,
    check: (HarnessRuntime, StubHarnessUsageProvider, HarnessStreamModel, UUID) throws -> Void
  ) throws {
    let provider = StubHarnessUsageProvider()
    HarnessUsageProviderFactory.makeOverride = { provider }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    let gate = TestScratch.caseDir.appendingPathComponent("child")
    defer {
      try? Data().write(to: gate)
      DisplaySupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let commands = HarnessAgyConversationCommands()
    var first = true
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandAgy] = first ? commands.first : commands.second
      let fake = "'\(HarnessTestSupport.fakeACPPath)' --cli-style "
      layer[SettingKeys.harnessAdapterCommandCodex] = fake + "codex"
      layer[SettingKeys.harnessAdapterCommandClaude] =
        fake + "claude --add-model default --default-model-description "
        + (first ? "Sonnet" : "Opus")
      return EffectiveSettings(layer)
    }
    try runtime.configStore.setGlobalFallbackPriority([DisplaySupport.fake(kind, model)])
    let parent = try commands.open(in: runtime, workspace: workspace, kind: .codex)
    parent.submitHuman(
      try DisplaySupport.toolLine(
        "Agent",
        [
          "cli": kind.rawValue, "model": model, "prompt": "!await-file \(gate.path)\n!say 子",
        ]))
    pumpMain(
      until: {
        DisplaySupport.deliveredItems(in: parent, sessionId: "s2").count == 1
          && runtime.usageStore.canRefreshManually
      }, "子セッションの入力配信")
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: parent.conversationId)), cwd: parent.cwd,
      binding: .fresh())
    defer { body.detachForClose() }
    body.attachHub(parent)
    let stream = HarnessStreamModel(body: body, usageStore: runtime.usageStore)
    stream.efforts = HarnessDefaultEffortSource(
      configStore: runtime.configStore, probeStore: runtime.modelProbeStore, folder: { parent.cwd },
      probeSource: { runtime.probeSource(for: $0, workspaceId: workspace) })
    stream.inspectSession("s2")
    first = false
    try check(runtime, provider, stream, workspace)
  }
}
