import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WindowControllerHarnessAdapterTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport
  typealias AdapterSupport = HarnessAdapterTestSupport

  var repo: TempGitRepo!

  override func setUpWithError() throws {
    try super.setUpWithError()
    repo = try TempGitRepo()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try Support.stageBundledOrbeMcp()
  }

  func fakeACPCommand(cliStyle: String = "claude") -> String {
    "'\(HarnessTestSupport.fakeACPPath)' --cli-style \(cliStyle)"
  }

  func restoreWorkspaces(
    _ workspaces: [WorkspaceState],
    active: Int = 0,
    global: SettingsLayer = SettingsLayer(),
    manualAgent: HarnessAgentKind? = nil
  ) throws -> WindowController {
    SettingsPersistence.saveGlobal(global)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: active, workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    let wc = WindowController(window: OrbeWindowFake())
    if let manualAgent {
      try wc.harnessConfigStore.recordManualSelection(kind: manualAgent, model: nil)
    }
    return wc
  }

  func seedSavedConversation(id: UUID, cwd: String, kind: HarnessAgentKind = .claude) {
    let store = HarnessConversationStore.open(pruneOnOpen: false)
    defer { store.close() }
    let now = Date(timeIntervalSince1970: 1_760_000_000)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: cwd, workspaceId: UUID(), workspaceRootPath: cwd,
          title: "保存会話", createdAt: now, updatedAt: now, clearClosure: false,
          sessions: [
            .init(
              id: "s1", seq: 1, kind: kind, parentId: nil, agent: nil, agentSource: nil,
              model: "fake-small", agentSessionId: "agent-s1", startSeq: 0,
              newEntries: [.message(text: "hello")])
          ])))
  }

  func testOpenSettingsModalFocusAndWeakTab() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    try autoreleasepool {
      let opened = try XCTUnwrap(
        wc.session.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "!say setup"))
      let harnessTab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
      let body = try XCTUnwrap(harnessTab.harnessBody)
      pumpMain(until: { !body.isConnecting && body.connectFailure != nil }, "未導入失敗へ到達")

      for modal: AppShellModel.Overlay in [.languageSelect, .onboarding, .updateChanges] {
        wc.model.overlay = modal
        wc.openHarnessAdapterSettings(focusing: .claude, sourceTab: harnessTab)
        XCTAssertEqual(wc.presentedOverlay, modal, "モーダル \(modal) 中は上書きしない")
        XCTAssertNil(wc.session.pendingAdapterRetryTab)
      }
      wc.model.overlay = .none

      wc.openHarnessAdapterSettings(focusing: nil, sourceTab: harnessTab)
      XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
      let ctrl = try XCTUnwrap(
        wc.model.settingsPalette?.activeSubpalette as? HarnessAdaptersSubpaletteController)
      XCTAssertEqual(ctrl.page, .list)
      XCTAssertTrue(wc.session.pendingAdapterRetryTab === harnessTab)

      let streamModel = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
      streamModel.actions.onOpenAdapterSettings(.codex)
      XCTAssertEqual(ctrl.page, .detail(.codex))
      XCTAssertTrue(wc.session.pendingAdapterRetryTab === harnessTab)

      wc.dismissPalette()
      XCTAssertNil(wc.session.pendingAdapterRetryTab, "操作 0 件のパレット閉鎖で遷移元タブをクリア")
      wc.openHarnessAdapterSettings(focusing: .codex, sourceTab: harnessTab)
      wc.showWorkspacePalette()
      XCTAssertNil(wc.session.pendingAdapterRetryTab, "別オーバーレイへの差し替えで遷移元タブをクリア")
      wc.dismissPalette()
      wc.session.pendingAdapterRetryTab = harnessTab
      wc.showSettingsPalette()
      XCTAssertNil(wc.session.pendingAdapterRetryTab, "通常の ⌘, で開くと遷移元タブをクリア")
      wc.dismissPalette()
      wc.openHarnessAdapterSettings(focusing: .claude, sourceTab: harnessTab)
      XCTAssertTrue(wc.session.pendingAdapterRetryTab === harnessTab)
      wc.session.closeTab(harnessTab, origin: .controlAPI)
    }
    nextTurn()
    XCTAssertNil(wc.session.pendingAdapterRetryTab, "閉鎖済みタブを強参照保持してリークさせない")
    wc.dismissPalette()
  }

  func makeCodexFakeACPTransport(
    downloadGate: AsyncGate? = nil,
    shouldFailDownload: Bool = false
  ) throws -> StubHarnessAdapterHTTPTransport {
    try AdapterSupport.makeRegistryTransport(
      [.codex: fakeACPDistribution(.codex)], version: "0.10.0",
      beforeDownload: {
        if let downloadGate {
          _ = await downloadGate.wait(resumeOnCancel: false)
          try Task.checkCancellation()
        }
        if shouldFailDownload {
          throw HarnessAdapterError.httpError(statusCode: 500)
        }
      })
  }

  func fakeACPDistribution(_ kind: HarnessAgentKind) -> AdapterSupport.RegistryDistribution {
    .binary(
      script: "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style \(kind.rawValue)"
        + " \"$@\"\n")
  }

  func testFreshAutoRetryLatestKindAndInput() throws {
    let transport = try makeCodexFakeACPTransport()
    let prevFactory = HarnessAdapterHTTPTransportFactory.makeOverride
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    defer { HarnessAdapterHTTPTransportFactory.makeOverride = prevFactory }

    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      manualAgent: .codex)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let bgOpened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say background", selection: .unselected))
    let fgOpened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say auto-reconnected", selection: .tab))
    let bgTab = try XCTUnwrap(wc.session.controlResolveTab(bgOpened.tabId))
    let fgTab = try XCTUnwrap(wc.session.controlResolveTab(fgOpened.tabId))
    let bgBody = try XCTUnwrap(bgTab.harnessBody)
    let fgBody = try XCTUnwrap(fgTab.harnessBody)
    pumpMain(
      until: {
        !bgBody.isConnecting && !fgBody.isConnecting
          && bgBody.connectFailure == .adapterNotInstalled(.codex)
          && fgBody.connectFailure == .adapterNotInstalled(.codex)
      }, "両タブとも codex 未導入失敗で停止")

    wc.openHarnessAdapterSettings(focusing: .codex, sourceTab: fgTab)
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .global)
    nextTurn()
    XCTAssertEqual(fgBody.connectFailure, .adapterNotInstalled(.codex))
    XCTAssertTrue(wc.session.pendingAdapterRetryTab === fgTab, "自動再接続の発火前は遷移元タブを保持")

    wc.harnessAdapterCoordinator.fetchRegistry()
    pumpMain(until: { wc.harnessAdapterCoordinator.registrySnapshot != nil }, "registry 取得")
    wc.harnessAdapterCoordinator.install(kind: .codex)
    pumpMain(
      until: {
        guard case .live(let hub) = fgBody.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      }, "codex の導入で自動再接続し pendingFirstInput が自動送信される")

    guard case .live(let hub) = fgBody.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("auto-reconnected"))
    XCTAssertNil(fgBody.pendingFirstInput)
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette, "自動再接続で設定パレットを閉じない")
    XCTAssertNil(
      wc.session.pendingAdapterRetryTab,
      "パレット開中の自動再接続発火でも onOperationsBecameIdle に依らず pendingAdapterRetryTab を消費クリア")
    XCTAssertEqual(
      wc.harnessAdapterCoordinator.noticeByKind[.codex],
      .installed(HarnessSemVer(major: 0, minor: 10, patch: 0), autoRetried: true))
    XCTAssertFalse(bgBody.isConnecting, "無関係な背景タブは自動再接続しない")
    XCTAssertNil(bgBody.connectFailure, "原因が解消した背景タブは失敗表示を解いてドラフトへ戻る")
    XCTAssertEqual(
      wc.harnessHost(of: bgBody)?.streamModel?.composer.draft, "!say background", "送らずに入力欄へ残す")
  }

  func testSavedKindAndWorkspaceScopeIsolation() throws {
    let otherDir = TestScratch.caseDir.appendingPathComponent("ws-other", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    let savedId = UUID()
    seedSavedConversation(id: savedId, cwd: repo.root, kind: .claude)

    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [.terminal(cwd: repo.root), .harness(cwd: repo.root, conversationId: savedId)]),
      WorkspaceState(name: "other", rootPath: otherDir.path, activeTab: 0, tabs: []),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let savedTab = wc.current.tabs[1]
    let savedBody = try XCTUnwrap(savedTab.harnessBody)
    wc.session.select(.tab(savedTab))
    pumpMain(
      until: {
        !savedBody.isConnecting && savedBody.connectFailure == .adapterNotInstalled(.claude)
      },
      ".saved で claude 未導入停止")

    wc.openHarnessAdapterSettings(focusing: .claude, sourceTab: savedTab)

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .workspace, target: wc.workspaces[0])
    nextTurn()
    XCTAssertEqual(savedBody.connectFailure, .adapterNotInstalled(.claude))

    let claudeBody =
      "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style claude \"$@\"\n"
    _ = try AdapterSupport.seedManagedBinary(
      in: try harnessAdaptersFolder(),
      seed: .init(kind: .claude, version: "1.0.0", body: claudeBody))
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[1])
    nextTurn()
    XCTAssertEqual(
      savedBody.connectFailure, .adapterNotInstalled(.claude),
      "他 workspace スコープの設定変更は WS0 のタブへ波及しない")

    XCTAssertTrue(wc.session.pendingAdapterRetryTab === savedTab, "自動再接続の発火前は遷移元タブを保持")
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[0])
    pumpMain(
      until: {
        if case .live = savedBody.binding { return true }
        return false
      }, "一致種別＋対象 WS 設定で .saved が自動再接続")
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
    XCTAssertNil(
      wc.session.pendingAdapterRetryTab,
      "パレット開中の設定変更自動再接続でも pendingAdapterRetryTab を消費クリア")
  }
}

extension WindowControllerHarnessAdapterTests {
  func testTerminationGuardBlocksAutoRetry() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      manualAgent: .codex)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "終了ガード確認", selection: .tab))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    XCTAssertFalse(body.isConnecting, "未導入の選択中 CLI は接続中を経由せず同期で失敗する")
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(.codex))

    wc.session.beginTerminationGuard()
    XCTAssertTrue(
      wc.harnessAdapterCoordinator.isTerminating,
      "beginTerminationGuard が adapterCoordinator へ終了ガードを伝播する")
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .global)
    XCTAssertEqual(
      wc.session.reconcileHarnessTabsAfterChange(.adapterAvailabilityChanged([.codex])), [],
      "終了ガード後は自動再接続を遮断")
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(.codex))
  }
}
