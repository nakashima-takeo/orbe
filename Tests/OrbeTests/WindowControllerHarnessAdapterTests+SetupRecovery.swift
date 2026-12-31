import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  func testAdapterSetupRequiredManagedInstallRepairAndSavedNilKindFallbackAutoRetry() throws {
    try breakManagedCodexAdapter()

    let transport = try makeCodexFakeACPTransport()
    let prevFactory = HarnessAdapterHTTPTransportFactory.makeOverride
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    defer { HarnessAdapterHTTPTransportFactory.makeOverride = prevFactory }

    let savedId = UUID()
    seedSavedConversation(id: savedId, cwd: repo.root, kind: .codex)

    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0,
          tabs: [.terminal(cwd: repo.root), .harness(cwd: repo.root, conversationId: savedId)])
      ],
      manualAgent: .codex)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "修復完了後送信"))
    let freshTab = try XCTUnwrap(wc.current.tabs.first { $0.id == opened.tabId })
    let freshBody = try XCTUnwrap(freshTab.harnessBody)
    waitForAdapterSetupRequired(body: freshBody, kind: .codex, ".fresh タブが管理導入破損停止")

    wc.session.select(1)
    let savedBody = try XCTUnwrap(wc.current.tabs[1].harnessBody)
    waitForAdapterSetupRequired(body: savedBody, kind: .codex, ".saved タブが管理導入破損停止")

    guard case .saved(let savedConv, _) = savedBody.binding else {
      return XCTFail(".saved 状態を期待: \(savedBody.binding)")
    }
    savedBody.applySavedConversation(
      savedConv,
      failure: HarnessConnectFailure.from(
        HarnessAdapterError.unsafeManagedPath("payload のディレクトリ名表記不一致")))

    wc.openHarnessAdapterSettings(focusing: .codex, sourceTab: freshTab)
    wc.harnessAdapterCoordinator.fetchRegistry()
    pumpMain(until: { wc.harnessAdapterCoordinator.registrySnapshot != nil }, "registry 取得")
    wc.harnessAdapterCoordinator.install(kind: .codex)
    pumpMain(until: { !wc.harnessAdapterCoordinator.hasActiveOperations }, "codex 管理導入修復完了")

    waitForDeliveredLive(body: freshBody, contains: "修復完了後送信", ".fresh が再接続")
    pumpMain(
      until: {
        if case .live = savedBody.binding { true } else { false }
      }, "failedKind == nil の .saved も s1.kind フォールバックで自動再接続する")
  }

  func testUninstallRecoveryAutoRetriesWhenShellPATHResolvesAndSkipsWhenUnresolved() throws {
    let pathDir = TestScratch.caseDir.appendingPathComponent("uninstall-path", isDirectory: true)
    try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
    let claudeBody =
      "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style claude \"$@\"\n"
    _ = try AdapterSupport.makeExecutable(
      in: pathDir, name: HarnessAgentKind.claude.pathExecutable, body: claudeBody)
    let testPath = "\(pathDir.path):/usr/bin:/bin"
    AdapterSupport.useShellPath(testPath)

    for kind: HarnessAgentKind in [.claude, .codex] {
      let dir = try harnessAdaptersFolder().appendingPathComponent(kind.rawValue, isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try Data("{broken".utf8).write(to: dir.appendingPathComponent("current.json"))
    }

    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      manualAgent: .claude)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let claudeOpened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say uninstall-recovered", selection: .tab))
    let claudeTab = try XCTUnwrap(wc.session.controlResolveTab(claudeOpened.tabId))
    let claudeBodyState = try XCTUnwrap(claudeTab.harnessBody)
    waitForAdapterSetupRequired(body: claudeBodyState, kind: .claude, "claude 破損停止")

    wc.openHarnessAdapterSettings(focusing: .claude, sourceTab: claudeTab)
    wc.harnessAdapterCoordinator.uninstall(kind: .claude)
    waitForDeliveredLive(
      body: claudeBodyState, contains: "uninstall-recovered",
      "uninstall 後の ShellPATH 回復で自動再接続と初回入力送信が完了する")
    XCTAssertEqual(
      wc.harnessAdapterCoordinator.noticeByKind[.claude], .uninstalled(autoRetried: true))

    wc.dismissPalette()
    try wc.harnessConfigStore.recordManualSelection(kind: .codex, model: nil)
    let codexOpened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say still-broken", selection: .tab))
    let codexTab = try XCTUnwrap(wc.session.controlResolveTab(codexOpened.tabId))
    let codexBodyState = try XCTUnwrap(codexTab.harnessBody)
    waitForAdapterSetupRequired(body: codexBodyState, kind: .codex, "codex 破損停止")

    wc.openHarnessAdapterSettings(focusing: .codex, sourceTab: codexTab)
    wc.harnessAdapterCoordinator.uninstall(kind: .codex)
    pumpMain(
      until: { !wc.harnessAdapterCoordinator.isOperationActive(for: .codex) }, "codex uninstall 完了")
    XCTAssertEqual(
      wc.harnessAdapterCoordinator.noticeByKind[.codex], .uninstalled(autoRetried: false))
    XCTAssertFalse(codexBodyState.isConnecting, "未解決のままなら再接続しない")
    XCTAssertEqual(
      codexBodyState.connectFailure, .adapterNotInstalled(.codex),
      "破損導入物の削除後は最新の診断（未導入）で停止を維持する")
    XCTAssertEqual(
      wc.harnessHost(of: codexBodyState)?.streamModel?.composer.draft, "!say still-broken",
      "入力欄の初回入力は送らずに残す")
  }

  func breakManagedCodexAdapter() throws {
    let codexDir = try harnessAdaptersFolder().appendingPathComponent("codex", isDirectory: true)
    try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
    try Data("{broken".utf8).write(to: codexDir.appendingPathComponent("current.json"))
  }

  func waitForAdapterSetupRequired(
    body: HarnessTabBody, kind: HarnessAgentKind, _ message: String
  ) {
    pumpMain(
      until: {
        if case .adapterSetupRequired(let error) = body.connectFailure, error.focusKind == kind {
          return !body.isConnecting
        }
        return false
      }, message)
  }

  private func waitForDeliveredLive(
    body: HarnessTabBody, contains expected: String, _ message: String
  ) {
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return hub.entries(forSession: "s1").contains {
          if case .delivered(let items, _) = $0 {
            return items.contains { $0.shown.contains(expected) }
          }
          return false
        }
      }, message)
  }
}
