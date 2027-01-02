import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessListModelsRuntimeTests {
  func testWaitingChildsVerifiedWeeklyPoolAgreesWithNextDelegationAndList() throws {
    typealias Support = HarnessEngineTestSupport
    HarnessModelProbeProviderFactory.makeOverride = { StubHarnessModelProbeProvider() }
    HarnessUsageProviderFactory.makeOverride = { StubHarnessUsageProvider() }
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      Support.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let script = try HarnessTestSupport.makeClaudeDescScript()
    let workspace = UUID()
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandClaude] = "'\(script)' 'Sonnet 4.6'"
      layer[SettingKeys.harnessAdapterCommandCodex] =
        "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
      layer[SettingKeys.harnessAdapterCommandAgy] = HarnessAgyConversationCommands().first
      return EffectiveSettings(layer)
    }
    _ = try openClaudeHub(in: runtime, script: script, desc: "Sonnet 4.6")
    let parent = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: workspace, kind: .codex)
    let world = HarnessFallbackWorld(chain: [Support.fake(.agy)])
    world.install(on: parent)
    parent.submitHuman(
      try Support.toolLine("Agent", ["cli": "agy", "prompt": "!prompt-error -32003 {}"]))
    pumpMain(until: { HarnessAutoFallbackProbe.isWaitingRecovery(parent, "s2") }, "子の回復待ち")
    try installClaudeWeeklyQuota(on: runtime)
    try runtime.configStore.setPoolReserved(false, kind: .claude, poolId: "seven_day_sonnet")
    world.quotas[.claude] = runtime.usageStore.quota(for: .claude)
    world.chain = [Support.fake(.codex)]
    let opus = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [
        .init(value: "default", name: "Opus 4.6", description: "Opus 4.6")
      ])
    parent.recordModelChoice(
      opus, from: runtime.probeSource(for: .claude, workspaceId: workspace),
      isRecoveryVerification: true)
    let item = try XCTUnwrap(
      listClaudeModels(in: runtime, workspaceId: workspace, currentHub: parent).first)
    XCTAssertEqual(item["name"], .string("Opus 4.6"))
    XCTAssertEqual(item["available"], .bool(false))
    XCTAssertEqual(item["exhausted"], .bool(true))
    XCTAssertEqual(item["poolIds"], .array([.string("plan"), .string("seven_day_opus")]))
    try assertClaudeLaunchRow(in: runtime, parent: parent)
    parent.submitHuman(
      try Support.toolLine("Agent", ["cli": "claude", "model": "default", "prompt": "!say 作業"]))
    Support.waitForOutcomes(in: parent, atLeast: 2)
    XCTAssertEqual(parent.sessionSnapshot(id: "s3")?.kind, .codex)
  }

  private func assertClaudeLaunchRow(in runtime: HarnessRuntime, parent: HarnessHub) throws {
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: parent.conversationId)),
      cwd: parent.cwd, binding: .fresh())
    defer { body.detachForClose() }
    body.attachHub(parent)
    let stream = HarnessStreamModel(body: body, usageStore: runtime.usageStore)
    let target = HarnessModelPaletteTarget.live(
      stream: stream, hub: parent, runtime: runtime,
      settings: { runtime.effectiveSettingsForWorkspace(parent.workspaceId) },
      openAdapterSettings: { _ in })
    let palette = try XCTUnwrap(
      HarnessModelPaletteModel(
        workspaceId: parent.workspaceId, tabId: 1, target: target,
        localization: LocalizationStore(language: .ja)))
    let row = try XCTUnwrap(palette.content.rows.first { $0.id == "claude/option/default" })
    XCTAssertEqual(row.label, "default")
    XCTAssertTrue(row.isUnavailable)
    XCTAssertEqual(row.trailing, "7d 100%")
  }
}
