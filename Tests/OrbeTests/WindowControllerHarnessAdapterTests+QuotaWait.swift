import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  private func agyCommand(profile: String) -> String {
    let base =
      "PROFILE=\(profile) '\(HarnessTestSupport.fakeACPPath)' acp --cli-style agy --add-model gemini-pro"
    guard profile == "A" else { return base }
    return base + " "
      + HarnessRequestLog().launchArguments.map(ShellWord.quoted).joined(separator: " ")
  }

  private func backgroundUsage(_ wc: WindowController) throws -> HarnessAgyUsageCommand {
    let runtime = wc.harnessRuntime
    let settings = runtime.effectiveSettingsForWorkspace(wc.workspaces[1].id)
    let adapter = try runtime.adapterResolver.resolveCommand(for: .agy, settings: settings)
    return try XCTUnwrap(HarnessAgyUsageCommand(adapterCommand: adapter))
  }

  private func openAgyConversation(
    provider: StubHarnessUsageProvider, origin: HarnessConversationOrigin = .manual
  ) throws -> (WindowController, HarnessHub) {
    HarnessUsageProviderFactory.makeOverride = { provider }
    var front = SettingsLayer()
    front[SettingKeys.harnessAdapterCommandAgy] = "front acp"
    var settings = SettingsLayer()
    settings[SettingKeys.harnessAdapterCommandAgy] = agyCommand(profile: "A")
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "front", rootPath: repo.root, activeTab: 0, tabs: [], settingsOverride: front),
      WorkspaceState(
        name: "background", rootPath: repo.root, activeTab: 0, tabs: [], settingsOverride: settings),
    ])
    wc.harnessUsageStore.monotonicNow = { 1_000 }
    let background = wc.workspaces[1]
    let hub = try Support.awaitMain {
      try await wc.harnessHubRegistry.openNew(
        Support.makeOptions(
          workspaceId: background.id, kind: .agy, model: "gemini-pro", origin: origin,
          autoFallbackDisabled: true,
          launcher: wc.session.makeHarnessAdapterLauncher(for: background)))
    }
    return (wc, hub)
  }

  func testAgyWarningIsVerifiedWithTheCommandOfTheActiveConnection() throws {
    let provider = StubHarnessUsageProvider()
    let (wc, hub) = try openAgyConversation(provider: provider)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let command = agyCommand(profile: "A")
    let usage = try backgroundUsage(wc)
    let stale = AsyncGate()
    provider.gates.set([stale])
    defer { stale.release() }
    let original = Task { @MainActor in
      await hub.verifyAgyQuotaExhaustion(forModel: nil, usage: usage)
    }
    pumpMain(until: { stale.hasEntered })
    XCTAssertEqual(provider.calls.get().map(\.command), [command])
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, agyCommand(profile: "B")),
      scope: .workspace, target: wc.workspaces[1])
    XCTAssertTrue(
      stale.wasCancelled,
      "設定反映直後に取消が届かなければ、testAgyJobVerificationUsesTheConversationWorkspaceDuringFrontChanges"
        + " で同じ時点に取消の有無を判定できません。")
    XCTAssertFalse(wc.harnessUsageStore.isAnyRefreshing)
    XCTAssertEqual(try Support.awaitMain { await original.value }, .inconclusive)
    let pool = HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil)
    provider.outcomes.set([.agy: .loaded(pools: [pool], overage: nil)])
    hub.submitHuman("!say ⚠ Quota exceeded.")
    Support.waitForOutcomes(in: hub, atLeast: 1)
    let sent = HarnessRequestLog().sent
    XCTAssertEqual(sent.filter { $0 == "initialize" }.count, 1)
    XCTAssertEqual(sent.filter { $0 == "session/prompt" }.count, 1)
    XCTAssertFalse(sent.contains("session/resume"))
    XCTAssertEqual(provider.calls.get().map(\.command), [command, command])
    XCTAssertEqual(
      HarnessAutoFallbackProbe.outcomes(hub).last,
      .failed(reason: HarnessMessages.agyQuotaExceededError, waits: []))
  }

  func testAgyJobVerificationUsesTheConversationWorkspaceDuringFrontChanges() throws {
    let provider = StubHarnessUsageProvider()
    let (wc, hub) = try openAgyConversation(provider: provider, origin: .job)
    let current = AsyncGate()
    let refresh = AsyncGate()
    provider.gates.set([current, refresh])
    defer {
      current.release()
      refresh.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let usage = try backgroundUsage(wc)
    let check = Task { @MainActor in
      await hub.verifyAgyQuotaExhaustion(forModel: nil, usage: usage)
    }
    pumpMain(until: { current.hasEntered })
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandAgy, "updated acp"), scope: .workspace)
    XCTAssertFalse(current.wasCancelled)
    pumpMain(until: { refresh.hasEntered })
    XCTAssertEqual(provider.calls.get().map(\.command), [agyCommand(profile: "A"), "updated acp"])
    let pool = HarnessFallbackFixtures.pool("gemini", fiveHour: 100, resetsIn: nil)
    provider.outcomes.set([.agy: .loaded(pools: [pool], overage: nil)])
    current.release()
    let result = try Support.awaitMain { await check.value }
    guard case .exhausted(let verified, _) = result else {
      return XCTFail("接続時と同じ実行先で上限を確認できません。")
    }
    XCTAssertEqual(verified.quota.pools, [pool])
    XCTAssertEqual(wc.harnessUsageStore.agyQuota(for: usage.adapterCommand)?.pools, [pool])
    XCTAssertEqual(wc.harnessUsageStore.quota(for: .agy).pools, [])
    let update = wc.harnessUsageStore.refresh(kinds: [.agy])
    refresh.release()
    Support.awaitMainVoid { await update.value }
    XCTAssertFalse(wc.harnessUsageStore.isAnyRefreshing)
  }

  func testConversationWaitingForQuotaHandsOffWhenInstallStarts() throws {
    let gate = AsyncGate()
    let transport = try makeCodexFakeACPTransport(downloadGate: gate)
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    let wc = try openWorkspacesPreferringClaudeThenCodex()
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let hub = try startConversationWaitingForClaudeQuota(in: wc, workspaceIndex: 0)
    let coordinator = wc.harnessAdapterCoordinator
    coordinator.fetchRegistry()
    pumpMain(until: { coordinator.registrySnapshot != nil }, "Registry の確認")

    coordinator.install(kind: .codex)
    pumpMain(until: { hub.isParentHandoffInProgress }, "導入の開始で codex への引き継ぎを始める")
    gate.release()
    pumpMain(until: { hub.rootSession.kind == .codex }, "導入の完了で codex へ引き継ぐ")
  }

  func testConversationWaitingForQuotaHandsOffWhenCommandIsSetInBackgroundWorkspace() throws {
    let wc = try openWorkspacesPreferringClaudeThenCodex()
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let hub = try startConversationWaitingForClaudeQuota(in: wc, workspaceIndex: 1)

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .workspace, target: wc.workspaces[1])
    pumpMain(until: { hub.rootSession.kind == .codex }, "codex へ引き継ぐ")
  }

  private func openWorkspacesPreferringClaudeThenCodex() throws -> WindowController {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let wc = try restoreWorkspaces(
      ["front", "background"].map {
        WorkspaceState(name: $0, rootPath: repo.root, activeTab: 0, tabs: [])
      }, global: global)
    try wc.harnessConfigStore.setGlobalFallbackPriority(
      [
        HarnessFallbackCandidate(kind: .claude, model: "fake-small"),
        HarnessFallbackCandidate(kind: .codex, model: "fake-large"),
      ])
    return wc
  }

  private func startConversationWaitingForClaudeQuota(
    in wc: WindowController, workspaceIndex: Int
  ) throws -> HarnessHub {
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: workspaceIndex, cwd: repo.root,
        firstInput: "!say 途中\n!prompt-error-on claude/fake-small -32003 {}",
        selection: workspaceIndex == 0 ? .tab : .unselected))
    let body = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId)?.harnessBody)
    var waiting: HarnessHub?
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding,
          HarnessAutoFallbackProbe.isWaitingRecovery(hub)
        else { return false }
        waiting = hub
        return true
      }, "前提: claude の上限で回復を待つ")
    return try XCTUnwrap(waiting)
  }
}
