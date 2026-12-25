import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 上限の回復を待つ会話が、優先順の別の CLI が使えるようになった時点で、その CLI へ引き継いで続けることを守る。
///
/// 壊れると何が起きるか: 上限で止まった会話を進めるために別の CLI を用意しても、次の再確認の時刻まで会話が止まったままになる。
extension WindowControllerHarnessAdapterTests {
  /// 導入の完了を待たず、開始した時点で引き継ぎを始める。
  func testConversationWaitingForQuotaHandsOffWhenInstallStarts() throws {
    let gate = AsyncGate()
    let transport = try makeCodexFakeACPTransport(downloadGate: gate)
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    let wc = try openWorkspacesPreferringClaudeThenCodex()
    defer {
      gate.release()
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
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

  /// 前面でない workspace の会話も、その workspace にアダプタのコマンドを設定した時点で引き継ぐ。
  func testConversationWaitingForQuotaHandsOffWhenCommandIsSetInBackgroundWorkspace() throws {
    let wc = try openWorkspacesPreferringClaudeThenCodex()
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let hub = try startConversationWaitingForClaudeQuota(in: wc, workspaceIndex: 1)

    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .workspace, target: wc.workspaces[1])
    pumpMain(until: { hub.rootSession.kind == .codex }, "codex へ引き継ぐ")
  }

  /// 前面と背面の 2 つの workspace を開く。優先順は claude → codex で、codex のアダプタは使えない。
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
      ], scope: .global)
    return wc
  }

  private func startConversationWaitingForClaudeQuota(
    in wc: WindowController, workspaceIndex: Int
  ) throws -> HarnessHub {
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: workspaceIndex, cwd: repo.root,
        firstInput: "!say 途中\n!prompt-error-on claude/fake-small -32003 {}",
        selects: workspaceIndex == 0))
    let body = try XCTUnwrap(wc.controlResolveTab(opened.tabId)?.harnessBody)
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
