import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` の「ACP アダプタを設定」からの直接遷移（`openHarnessAdapterSettings` のモーダル保護・
/// `nil`/`.some(kind)` 遷移・弱参照保持）と、アダプタ導入完了・設定変更後の自動再接続
/// （最新 `resolveDefaultKind` 照合・`pendingFirstInput` 自動送信・重複排除・他 WS 非波及・
/// `.saved` 固定種別・終了ガード・パレット非閉鎖）を守る。
///
/// 壊れると何が起きるか: モーダル表示中に「ACP アダプタを設定」の遷移がオーバーレイを上書きする、
/// 遷移元タブ参照がリークする、既定 CLI 変更後に過去 `missingKind` 足切りで自動再接続が取りこぼされる、
/// 関係ない背景タブや別 workspace タブで勝手に ACP が走り出す、または導入完了でパレットが勝手に閉じる。
@MainActor
final class WindowControllerHarnessAdapterTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport
  typealias AdapterSupport = HarnessAdapterTestSupport
  typealias TarGz = HarnessAdapterTarGzBuilder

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
    global: SettingsLayer = SettingsLayer()
  ) throws -> WindowController {
    SettingsPersistence.saveGlobal(global)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: active, workspaces: workspaces)
    try JSONEncoder().encode(file).write(to: workspacesFile())
    return WindowController(window: OrbeWindowFake())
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
              id: "s1", seq: 1, kind: kind, parentId: nil, role: nil, roleSource: nil,
              model: "fake-small", agentSessionId: "agent-s1", startSeq: 0,
              newEntries: [.message(text: "hello")])
          ])))
  }

  /// `openHarnessAdapterSettings` のモーダル保護、`nil`/`.some(kind)` 直接遷移
  /// （初回接続失敗バナーのアクション経由含む）、および `pendingAdapterRetryTab` 弱参照解放を守る。
  func testOpenSettingsModalFocusAndWeakTab() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    try autoreleasepool {
      let opened = try XCTUnwrap(
        wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "!say setup"))
      let harnessTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
      let body = try XCTUnwrap(harnessTab.harnessBody)
      pumpMain(until: { !body.isConnecting && body.connectFailure != nil }, "未導入失敗へ到達")

      // 1. モーダル 3 種表示中は何もせず overlay / pendingAdapterRetryTab を汚さない。
      for modal: AppShellModel.Overlay in [.languageSelect, .onboarding, .updateChanges] {
        wc.model.overlay = modal
        wc.openHarnessAdapterSettings(focusing: .claude, sourceTab: harnessTab)
        XCTAssertEqual(wc.presentedOverlay, modal, "モーダル \(modal) 中は上書きしない")
        XCTAssertNil(wc.pendingAdapterRetryTab)
      }
      wc.model.overlay = .none

      // 2. focusing: nil → 一覧先頭、バナーのアクション onOpenAdapterSettings(.codex) → .codex 詳細直接遷移。
      wc.openHarnessAdapterSettings(focusing: nil, sourceTab: harnessTab)
      XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
      let ctrl = try XCTUnwrap(
        wc.model.settingsPalette?.activeSubpalette as? HarnessAdaptersSubpaletteController)
      XCTAssertEqual(ctrl.page, .list)
      XCTAssertTrue(wc.pendingAdapterRetryTab === harnessTab)

      let streamModel = try XCTUnwrap(body.hostView.streamModel)
      streamModel.actions.onOpenAdapterSettings(.codex)
      XCTAssertEqual(ctrl.page, .detail(.codex))
      XCTAssertTrue(wc.pendingAdapterRetryTab === harnessTab)

      // 3. パレット閉鎖（操作 0 件）で pendingAdapterRetryTab がクリアされ、
      //    パレット開中での遷移元タブ閉鎖でも弱参照解放によりリークしない。
      wc.dismissPalette()
      XCTAssertNil(wc.pendingAdapterRetryTab, "操作 0 件のパレット閉鎖で遷移元タブをクリア")
      wc.openHarnessAdapterSettings(focusing: .claude, sourceTab: harnessTab)
      XCTAssertTrue(wc.pendingAdapterRetryTab === harnessTab)
      wc.closeTab(harnessTab, origin: .controlAPI)
    }
    nextTurn()
    XCTAssertNil(wc.pendingAdapterRetryTab, "閉鎖済みタブを強参照保持してリークさせない")
    wc.dismissPalette()
  }

  func makeCodexFakeACPTransport(
    downloadGate: AsyncGate? = nil,
    shouldFailDownload: LockedBox<Bool>? = nil
  ) -> StubHarnessAdapterHTTPTransport {
    let script = "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style codex \"$@\"\n"
    let archive = TarGz.buildTarGz([
      TarGz.file("bin/codex-acp", content: Data(script.utf8), mode: 0o755)
    ])
    let sha = AdapterSupport.sha256Hex(archive)
    let regJSON = """
      {
        "version": "1",
        "agents": [
          {
            "id": "codex-acp",
            "name": "Codex ACP",
            "version": "0.10.0",
            "distribution": {
              "binary": {
                "darwin-aarch64": {
                  "archive": "https://cdn.example.com/codex-acp.tar.gz",
                  "sha256": "\(sha)",
                  "cmd": "bin/codex-acp"
                }
              }
            }
          }
        ]
      }
      """
    return StubHarnessAdapterHTTPTransport(
      fetch: { _, _ in Data(regJSON.utf8) },
      download: { _, dest, _, _ in
        if let downloadGate {
          _ = await downloadGate.wait(resumeOnCancel: false)
          try Task.checkCancellation()
        }
        if shouldFailDownload?.get() == true {
          throw HarnessAdapterError.httpError(statusCode: 500)
        }
        try archive.write(to: dest)
        return Int64(archive.count)
      })
  }

  /// 実 `coordinator.install` 完了後の自動再接続で、`.fresh` が過去の `missingKind` ではなく最新
  /// `resolveDefaultKind` と照合されること、`pendingFirstInput` 自動送信・設定パレット非閉鎖・
  /// `Notice.autoRetried == true`・背景タブ非トリガを守る。
  func testFreshAutoRetryLatestKindAndInput() throws {
    let transport = makeCodexFakeACPTransport()
    let prevFactory = HarnessAdapterHTTPTransportFactory.makeOverride
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    defer { HarnessAdapterHTTPTransportFactory.makeOverride = prevFactory }

    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.claude.rawValue
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // 1. 背景タブ（無関係）と前面タブを、ともに初回入力付きで起動して claude 未導入で停止させる。
    let bgOpened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say background", selects: false))
    let fgOpened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say auto-reconnected", selects: true))
    let bgTab = try XCTUnwrap(wc.controlResolveTab(bgOpened.tabId))
    let fgTab = try XCTUnwrap(wc.controlResolveTab(fgOpened.tabId))
    let bgBody = try XCTUnwrap(bgTab.harnessBody)
    let fgBody = try XCTUnwrap(fgTab.harnessBody)
    pumpMain(
      until: {
        !bgBody.isConnecting && !fgBody.isConnecting
          && bgBody.connectFailure == .adapterNotInstalled(.claude)
          && fgBody.connectFailure == .adapterNotInstalled(.claude)
      }, "両タブとも claude 未導入失敗で停止")

    // 2. 失敗バナーの「ACP アダプタを設定」から設定パレットを開き（pendingAdapterRetryTab === activeTab）、
    //    既定 CLI を codex へ変更。
    wc.openHarnessAdapterSettings(focusing: .claude, sourceTab: fgTab)
    wc.applySetting(SettingChange(SettingKeys.harnessDefaultAgent, "codex"), scope: .global)
    // 未明示の CLI は最新既定の codex へそろい、失敗表示も codex 未導入へ変わる。claude コマンドを入れても
    // 最新既定は codex なので発火しない（過去 missingKind に引きずられない）。
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .global)
    nextTurn()
    XCTAssertEqual(fgBody.connectFailure, .adapterNotInstalled(.codex))
    XCTAssertTrue(wc.pendingAdapterRetryTab === fgTab, "自動再接続の発火前は遷移元タブを保持")

    // 3. 実 coordinator 経由で codex を導入完了 → 前面タブのみ自動再接続・firstInput 送信・パレット維持。
    wc.harnessAdapterCoordinator.fetchRegistry()
    pumpMain(until: { wc.harnessAdapterCoordinator.registrySnapshot != nil }, "registry 取得")
    wc.harnessAdapterCoordinator.install(kind: .codex)
    pumpMain(
      until: {
        guard case .live(let hub) = fgBody.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      }, "codex 導入完了で自動再接続し pendingFirstInput が自動送信される")

    guard case .live(let hub) = fgBody.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("auto-reconnected"))
    XCTAssertNil(fgBody.pendingFirstInput)
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette, "自動再接続で設定パレットを閉じない")
    XCTAssertNil(
      wc.pendingAdapterRetryTab,
      "パレット開中の自動再接続発火でも onOperationsBecameIdle に依らず pendingAdapterRetryTab を消費クリア")
    XCTAssertEqual(
      wc.harnessAdapterCoordinator.noticeByKind[.codex],
      .installed(HarnessSemVer(major: 0, minor: 10, patch: 0), autoRetried: true))
    XCTAssertFalse(bgBody.isConnecting, "無関係な背景タブは自動再接続しない")
    XCTAssertNil(bgBody.connectFailure, "原因が解消した背景タブは失敗表示を解いてドラフトへ戻る")
    XCTAssertEqual(
      bgBody.hostView.streamModel?.composer.draft, "!say background", "送らずに入力欄へ残す")
  }

  /// `.saved` の固定種別照合（`harness-default-agent`・別種別変更非トリガ）と、
  /// 他 workspace スコープ設定の非波及を守る。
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
      wc.finalizeHarnessForTermination()
    }

    let savedTab = wc.current.tabs[1]
    let savedBody = try XCTUnwrap(savedTab.harnessBody)
    wc.select(.tab(savedTab))
    pumpMain(
      until: {
        !savedBody.isConnecting && savedBody.connectFailure == .adapterNotInstalled(.claude)
      },
      ".saved で claude 未導入停止")

    wc.openHarnessAdapterSettings(focusing: .claude, sourceTab: savedTab)

    // 1. .saved は harness-default-agent 変更・別種別（codex）では発火しない。
    wc.applySetting(SettingChange(SettingKeys.harnessDefaultAgent, "codex"), scope: .global)
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .workspace, target: wc.workspaces[0])
    nextTurn()
    XCTAssertEqual(savedBody.connectFailure, .adapterNotInstalled(.claude))

    // 2. 外部導入等で WS0 自身が claude 解決可能な状態でも、他 WS（WS1）スコープ変更では発火しない。
    let claudeBody =
      "#!/bin/sh\nexec '\(HarnessTestSupport.fakeACPPath)' --cli-style claude \"$@\"\n"
    _ = try AdapterSupport.seedManagedBinary(
      in: try harnessAdaptersFolder(),
      seed: .init(kind: .claude, version: "1.0.0", body: claudeBody))
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[1])
    nextTurn()
    XCTAssertEqual(
      savedBody.connectFailure, .adapterNotInstalled(.claude),
      "他 workspace スコープの設定変更は WS0 のタブへ波及しない")

    // 3. 対象 WS（WS0）スコープの claude コマンド設定で .live へ自動再接続（パレットは維持・遷移元は消費クリア）。
    XCTAssertTrue(wc.pendingAdapterRetryTab === savedTab, "自動再接続の発火前は遷移元タブを保持")
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[0])
    pumpMain(
      until: {
        if case .live = savedBody.binding { return true }
        return false
      }, "一致種別＋対象 WS 設定で .saved が自動再接続")
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
    XCTAssertNil(
      wc.pendingAdapterRetryTab,
      "パレット開中の設定変更自動再接続でも pendingAdapterRetryTab を消費クリア")
  }
}

extension WindowControllerHarnessAdapterTests {
  /// `beginTerminationGuard()` 後はアダプタ変更・導入完了の自動再接続を発火しない。
  func testTerminationGuardBlocksAutoRetry() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.codex.rawValue
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "終了ガード確認", selects: true))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    XCTAssertFalse(body.isConnecting, "未導入の既定 CLI は接続中を経由せず同期で失敗する")
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(.codex))

    wc.beginTerminationGuard()
    XCTAssertTrue(
      wc.harnessAdapterCoordinator.isTerminating,
      "beginTerminationGuard が adapterCoordinator へ終了ガードを伝播する")
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .global)
    XCTAssertFalse(
      wc.reconcileHarnessTabsAfterChange(.adapterAvailable(.codex)),
      "終了ガード後は自動再接続を遮断")
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(.codex))
  }

  /// 設定パレット表示中に別 workspace へ切り替えた場合、開封時 workspace に固定されたスキル入力欄挿入は
  /// 切替先の入力可能なハーネスタブ（0 ターン目ドラフト）へ越境挿入しない。
  func testSettingsPaletteBlocksCrossWorkspaceComposerInsertion() throws {
    let dirB = TestScratch.caseDir.appendingPathComponent("ws-insert-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand(cliStyle: "claude")
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(name: "ws-a", rootPath: repo.root, activeTab: 0, tabs: []),
        WorkspaceState(name: "ws-b", rootPath: dirB.path, activeTab: 0, tabs: []),
      ],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let tabA = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil))
    let tabB = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 1, cwd: dirB.path, firstInput: nil))
    let bodyA = try XCTUnwrap(wc.controlResolveTab(tabA.tabId)?.harnessBody)
    let bodyB = try XCTUnwrap(wc.controlResolveTab(tabB.tabId)?.harnessBody)
    XCTAssertNotNil(bodyA.draftConfig, "前提: WS-A のハーネスタブはドラフトで待つ")
    XCTAssertNotNil(bodyB.draftConfig, "前提: WS-B のハーネスタブはドラフトで待つ")

    wc.switchWorkspace(to: 0)
    wc.showSettingsPalette()
    let ctx = try XCTUnwrap(wc.model.settingsPalette?.harnessSession?.context)
    XCTAssertTrue(ctx.canInsertIntoComposer())

    wc.switchWorkspace(to: 1)
    XCTAssertTrue(wc.canInsertIntoActiveHarnessComposer, "前提: 切替先 WS-B のドラフトも入力可能")
    XCTAssertFalse(ctx.canInsertIntoComposer(), "開封時 WS-A 以外へ切り替わったら挿入不可")
    XCTAssertFalse(ctx.insertIntoComposer("/skill "))
    XCTAssertEqual(bodyB.hostView.streamModel?.composer.draft, "")
  }
}
