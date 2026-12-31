import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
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
