import AppKit
import Foundation
import OrbeTestSupport
import SwiftUI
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
    try withDisplayedChild(.claude, model: "default") { runtime, _, stream, _ in
      try installClaudeSonnetAndOpusQuota(on: runtime.usageStore)
      stream.fallbackPolicy = HarnessFallbackPolicyReader(
        reservedPools: { [HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus")] },
        modelHints: { .init(claudeDefaultDescription: "Opus") })
      let state = stream.usageTarget.readState()
      XCTAssertEqual(state.activeKind, .claude)
      XCTAssertEqual(state.activeModel, "default")
      XCTAssertEqual(state.modelHints, .init(claudeDefaultDescription: "Sonnet"))
      try assertDisplayedClaudeUI(
        target: stream.usageTarget, expectedFooterPercent: "30%", expectsReserved: false,
        firstPopoverPercent: "30%", secondPopoverPercent: "82%")
    }
  }

  func testUsageFallsBackToPolicyModelHintsForDormantClaudeChild() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      DisplaySupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    try installClaudeSonnetAndOpusQuota(on: runtime.usageStore)
    let workspace = UUID()
    let fake = "'\(HarnessTestSupport.fakeACPPath)' --cli-style "
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandCodex] = fake + "codex"
      layer[SettingKeys.harnessAdapterCommandClaude] =
        fake + "claude --add-model default --default-model-description Sonnet"
      return EffectiveSettings(layer)
    }
    try runtime.configStore.setGlobalFallbackPriority([DisplaySupport.fake(.claude, "default")])
    let parent = try HarnessAgyConversationCommands().open(
      in: runtime, workspace: workspace, kind: .codex)
    parent.submitHuman(
      try DisplaySupport.toolLine(
        "Agent", ["cli": "claude", "model": "default", "prompt": "!say 完了"]))
    DisplaySupport.waitForOutcomes(in: parent, sessionId: "s2", atLeast: 1)
    DisplaySupport.waitForOutcomes(in: parent, atLeast: 1)
    let id = parent.conversationId
    DisplaySupport.shutdownAll(runtime.hubRegistry)
    let reopened = try DisplaySupport.awaitMain {
      try await runtime.hubRegistry.openResumed(
        conversationId: id,
        options: DisplaySupport.makeResumeOptions(
          launcher: runtime.makeAdapterLauncher {
            runtime.effectiveSettingsForWorkspace(workspace)
          }))
    }
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: reopened.conversationId)), cwd: reopened.cwd,
      binding: .fresh())
    defer { body.detachForClose() }
    body.attachHub(reopened)
    let stream = HarnessStreamModel(body: body, usageStore: runtime.usageStore)
    stream.fallbackPolicy = HarnessFallbackPolicyReader(
      reservedPools: { [HarnessQuotaPoolKey(kind: .claude, poolId: "seven_day_opus")] },
      modelHints: { .init(claudeDefaultDescription: "Opus") })
    stream.inspectSession("s2")
    let dormantState = stream.usageTarget.readState()
    XCTAssertEqual(dormantState.activeKind, .claude)
    XCTAssertNil(dormantState.modelHints)
    try assertDisplayedClaudeUI(
      target: stream.usageTarget, expectedFooterPercent: "82%", expectsReserved: true,
      firstPopoverPercent: "82%", secondPopoverPercent: "30%")
  }

  func testUsageFallsBackToPolicyModelHintsForRewindPreviewAndPrefersVerifiedChoice() throws {
    let runtime = HarnessRuntime.open(for: .absentOrEmpty)
    defer {
      DisplaySupport.shutdownAll(runtime.hubRegistry)
      runtime.finalizeForTermination()
    }
    let workspace = UUID()
    let fake = "'\(HarnessTestSupport.fakeACPPath)' --cli-style "
    runtime.effectiveSettingsForWorkspace = { _ in
      var layer = SettingsLayer()
      layer[SettingKeys.harnessAdapterCommandCodex] = fake + "codex"
      layer[SettingKeys.harnessAdapterCommandClaude] =
        fake + "claude --add-model default --default-model-description Sonnet"
      return EffectiveSettings(layer)
    }
    let hub = try DisplaySupport.awaitMain {
      try await runtime.hubRegistry.openNew(
        DisplaySupport.makeOptions(
          workspaceId: workspace, kind: .claude, model: "default",
          launcher: runtime.makeAdapterLauncher {
            runtime.effectiveSettingsForWorkspace(workspace)
          }))
    }
    hub.submitHuman("!say claude")
    DisplaySupport.waitForOutcomes(in: hub, atLeast: 1)
    let body = HarnessTabBody(
      conversationId: try XCTUnwrap(UUID(uuidString: hub.conversationId)), cwd: hub.cwd,
      binding: .fresh())
    defer { body.detachForClose() }
    body.attachHub(hub)
    let stream = HarnessStreamModel(body: body, usageStore: runtime.usageStore)
    let world = HarnessFallbackWorld(chain: [DisplaySupport.fake(.claude, "default")])
    world.install(on: hub)
    world.exhaust(.claude)
    hub.submitHuman("!say 待機")
    pumpMain(until: { HarnessAutoFallbackProbe.isWaitingRecovery(hub) })
    let opus = HarnessModelChoice(
      configId: "model", currentValue: "default",
      options: [.init(value: "default", name: "Default", description: "Opus 4.6")])
    hub.recordModelChoice(
      opus, from: runtime.probeSource(for: .claude, workspaceId: workspace),
      isRecoveryVerification: true)
    XCTAssertEqual(
      stream.usageTarget.readState().modelHints, .init(claudeDefaultDescription: "Opus 4.6"))

    world.recover(.claude)
    world.fireLatestTimer()
    DisplaySupport.waitForOutcomes(in: hub, atLeast: 2)
    let switched = try DisplaySupport.awaitMain {
      await hub.handoffRoot(to: .codex, model: .explicit("fake-small"), origin: .manual)
    }
    guard case .switched = switched else { return XCTFail("codex への切替") }
    hub.submitHuman("!say codex")
    DisplaySupport.waitForOutcomes(in: hub, atLeast: 3)
    stream.beginRewind()
    stream.stepRewind(.previous)
    stream.stepRewind(.previous)
    let rewindState = stream.usageTarget.readState()
    XCTAssertEqual(rewindState.activeKind, .claude)
    XCTAssertNil(rewindState.modelHints)
  }

  private func installClaudeSonnetAndOpusQuota(on store: HarnessUsageStore) throws {
    let raw =
      #"{"pools":[{"poolId":"seven_day_sonnet","state":"available","meters":["#
      + #"{"meterId":"seven_day_sonnet","usedPercent":30,"window":"P7D"}]},"#
      + #"{"poolId":"seven_day_opus","state":"available","meters":["#
      + #"{"meterId":"seven_day_opus","usedPercent":82,"window":"P7D"}]}]}"#
    let status = try XCTUnwrap(
      HarnessACPDecode.quotaStatus(try XCTUnwrap(HarnessJSONValue.parse(line: Data(raw.utf8)))))
    store.handleSignal(.quotaStatusUpdated(kind: .claude, status: status))
  }

  private func assertDisplayedClaudeUI(
    target: HarnessUsageTarget, expectedFooterPercent: String, expectsReserved: Bool,
    firstPopoverPercent: String, secondPopoverPercent: String
  ) throws {
    enableSwiftUIAccessibility()
    let footerWindow = OrbeWindowFake()
    footerWindow.setFrame(NSRect(x: 0, y: 0, width: 480, height: 48), display: false)
    footerWindow.contentView = NSHostingView(
      rootView: HarnessUsageFooterStrip(target: target, isOpen: false, onTap: {})
        .environment(\.localization, LocalizationStore(language: .ja)))
    defer { footerWindow.contentView = nil }
    flush(footerWindow)
    let footerTexts = try accessibilityStaticTexts(in: footerWindow)
    XCTAssertTrue(footerTexts.contains(expectedFooterPercent))
    XCTAssertEqual(
      footerTexts.contains(L10n.string(.harnessUsageReservedLabel, .ja)), expectsReserved)

    let popover = HarnessUsagePopoverModel(workspaceId: UUID(), tabId: 1, target: target)
    let popoverWindow = OrbeWindowFake()
    popoverWindow.setFrame(NSRect(x: 0, y: 0, width: 360, height: 480), display: false)
    popoverWindow.contentView = NSHostingView(
      rootView: HarnessUsagePopoverCard(model: popover, maxHeight: 480)
        .frame(width: 340)
        .environment(\.localization, LocalizationStore(language: .ja)))
    defer { popoverWindow.contentView = nil }
    flush(popoverWindow)
    let popoverTexts = try accessibilityStaticTexts(in: popoverWindow)
    let firstIndex = try XCTUnwrap(popoverTexts.firstIndex(of: firstPopoverPercent))
    let secondIndex = try XCTUnwrap(popoverTexts.firstIndex(of: secondPopoverPercent))
    XCTAssertLessThan(firstIndex, secondIndex)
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
