import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 非未導入アダプタ解決エラー（`.adapterSetupRequired`）に対する設定パレット経由の回復トリガ
/// （`.defaultAgentChanged`・管理導入修復 `.adapterAvailable`・`.saved` の `failedKind == nil` →
/// `s1.kind` フォールバック）を実 `WindowController` で結合検証する。
extension WindowControllerHarnessAdapterTests {
  /// `.adapterSetupRequired` で停止した `.fresh`（遷移元）・`.saved`（前面）に対し、
  /// 既定 CLI を解決可能な別 CLI へ変更（`.defaultAgentChanged`）すると `.fresh` のみ自動再接続し、
  /// 固定 CLI を持つ `.saved` は誤発火せず停止を維持することを守る。
  func testAdapterSetupRequiredDefaultAgentChangeRetriesOnlyFreshAndPreservesSavedKind() throws {
    let claudeDir = try harnessAdaptersFolder().appendingPathComponent("claude", isDirectory: true)
    try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
    try Data("{broken".utf8).write(to: claudeDir.appendingPathComponent("current.json"))

    let savedId = UUID()
    seedSavedConversation(id: savedId, cwd: repo.root, kind: .claude)

    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.claude.rawValue
    global[SettingKeys.harnessAdapterCommandCodex] = fakeACPCommand(cliStyle: "codex")

    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0,
          tabs: [.terminal(cwd: repo.root), .harness(cwd: repo.root, conversationId: savedId)])
      ],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "既定変更後送信"))
    let freshTab = try XCTUnwrap(wc.current.tabs.first { $0.id == opened.tabId })
    let freshBody = try XCTUnwrap(freshTab.harnessBody)
    waitForAdapterSetupRequired(body: freshBody, kind: .claude, ".fresh タブが管理導入破損停止")

    wc.select(1)
    let savedBody = try XCTUnwrap(wc.current.tabs[1].harnessBody)
    waitForAdapterSetupRequired(body: savedBody, kind: .claude, ".saved タブが管理導入破損停止")

    wc.openHarnessAdapterSettings(focusing: .claude, sourceTab: freshTab)
    wc.applySetting(
      SettingChange(SettingKeys.harnessDefaultAgent, HarnessAgentKind.codex.rawValue),
      scope: .global)
    waitForDeliveredLive(body: freshBody, contains: "既定変更後送信", ".fresh が codex へ自動再接続")
    if case .live(let hub) = freshBody.binding {
      XCTAssertEqual(hub.sessionSnapshot(id: "s1")?.kind, .codex)
    } else {
      XCTFail(".fresh が .live になっていない")
    }
    nextTurn()
    if case .adapterSetupRequired(let error) = savedBody.connectFailure, error.focusKind == .claude
    {
      XCTAssertFalse(savedBody.isConnecting, ".saved は別 CLI 既定変更で誤発火しない")
    } else {
      XCTFail(".saved が claude の .adapterSetupRequired を維持していない: \(savedBody.binding)")
    }
  }

  /// 管理導入物破損で `.adapterSetupRequired` 停止した `.fresh`（遷移元）と、`failedKind == nil` を経由する
  /// `.saved`（前面、`s1.kind` フォールバック）が、管理導入修復完了（`.adapterAvailable`）で自動再接続することを守る。
  func testAdapterSetupRequiredManagedInstallRepairAndSavedNilKindFallbackAutoRetry() throws {
    let codexDir = try harnessAdaptersFolder().appendingPathComponent("codex", isDirectory: true)
    try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
    try Data("{broken".utf8).write(to: codexDir.appendingPathComponent("current.json"))

    let transport = makeCodexFakeACPTransport()
    let prevFactory = HarnessAdapterHTTPTransportFactory.makeOverride
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    defer { HarnessAdapterHTTPTransportFactory.makeOverride = prevFactory }

    let savedId = UUID()
    seedSavedConversation(id: savedId, cwd: repo.root, kind: .codex)

    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.codex.rawValue
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0,
          tabs: [.terminal(cwd: repo.root), .harness(cwd: repo.root, conversationId: savedId)])
      ],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "修復完了後送信"))
    let freshTab = try XCTUnwrap(wc.current.tabs.first { $0.id == opened.tabId })
    let freshBody = try XCTUnwrap(freshTab.harnessBody)
    waitForAdapterSetupRequired(body: freshBody, kind: .codex, ".fresh タブが管理導入破損停止")

    wc.select(1)
    let savedBody = try XCTUnwrap(wc.current.tabs[1].harnessBody)
    waitForAdapterSetupRequired(body: savedBody, kind: .codex, ".saved タブが管理導入破損停止")

    // .saved の failedKind == nil（.unsafeManagedPath 経由）でも s1.kind == .codex へフォールバックする。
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

    waitForDeliveredLive(body: freshBody, contains: "修復完了後送信", ".fresh が .adapterAvailable で再接続")
    pumpMain(
      until: {
        if case .live = savedBody.binding { true } else { false }
      }, "failedKind == nil の .saved も s1.kind フォールバックで自動再接続する")
  }

  /// 破損管理導入物を `uninstall` で削除して `ShellPATH` 解決へ回復すると自動再接続と
  /// `Notice.uninstalled(autoRetried: true)` が発火し、未解決のままなら再接続せず `autoRetried: false` を立てる。
  func testUninstallRecoveryAutoRetriesWhenShellPATHResolvesAndSkipsWhenUnresolved() throws {
    let pathDir = TestScratch.caseDir.appendingPathComponent("uninstall-path", isDirectory: true)
    try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)
    let claudeBody =
      "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style claude \"$@\"\n"
    _ = try AdapterSupport.makeExecutable(
      in: pathDir, name: HarnessAgentKind.claude.pathExecutable, body: claudeBody)
    let testPath = "\(pathDir.path):/usr/bin:/bin"
    AppStatePersistence.save(AppStateFile(cachedShellPath: testPath, preferredLanguage: "ja"))
    ShellPATH.shared = ShellPATH(probe: { testPath })

    for kind: HarnessAgentKind in [.claude, .codex] {
      let dir = try harnessAdaptersFolder().appendingPathComponent(kind.rawValue, isDirectory: true)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try Data("{broken".utf8).write(to: dir.appendingPathComponent("current.json"))
    }

    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.claude.rawValue
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // 1. claude: 破損管理導入を削除して ShellPATH 解決へ回復 → 自動再接続・初回入力送信・autoRetried == true。
    let claudeOpened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say uninstall-recovered", selects: true))
    let claudeTab = try XCTUnwrap(wc.controlResolveTab(claudeOpened.tabId))
    let claudeBodyState = try XCTUnwrap(claudeTab.harnessBody)
    waitForAdapterSetupRequired(body: claudeBodyState, kind: .claude, "claude 破損停止")

    wc.openHarnessAdapterSettings(focusing: .claude, sourceTab: claudeTab)
    wc.harnessAdapterCoordinator.uninstall(kind: .claude)
    waitForDeliveredLive(
      body: claudeBodyState, contains: "uninstall-recovered",
      "uninstall 後の ShellPATH 回復で自動再接続と初回入力送信が完了する")
    XCTAssertEqual(
      wc.harnessAdapterCoordinator.noticeByKind[.claude], .uninstalled(autoRetried: true))

    // 2. codex: ShellPATH に実行体が無く未解決のまま → 再接続せず autoRetried == false・未導入として停止を維持。
    wc.dismissPalette()
    wc.applySetting(
      SettingChange(SettingKeys.harnessDefaultAgent, HarnessAgentKind.codex.rawValue),
      scope: .global)
    let codexOpened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say still-broken", selects: true))
    let codexTab = try XCTUnwrap(wc.controlResolveTab(codexOpened.tabId))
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
      codexBodyState.hostView.streamModel?.composer.draft, "!say still-broken", "入力欄の初回入力は送らずに残す")
  }

  private func waitForAdapterSetupRequired(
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
          if case .delivered(let items) = $0 {
            return items.contains { $0.shown.contains(expected) }
          }
          return false
        }
      }, message)
  }
}
