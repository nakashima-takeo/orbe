import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定パレットと他オーバーレイ・`.updateChanges` シート間の寿命契約を守る。
///
/// 壊れると何が起きるか: 別オーバーレイ差し替え後に裏で完了・失敗したアダプタ結果が閉鎖時の二重 `willLeave()`
/// で消失し、`.updateChanges` を閉じた際に旧設定パレットへ誤復帰する。また設定パレットから `.updateChanges`
/// を往復すると背面設定パレットのライブ更新や `pendingAdapterRetryTab` が破壊される。
extension WindowControllerHarnessAdapterTests {
  /// 別オーバーレイ差し替えで設定パレットを即時解放し、裏で着地した未確認結果の保持と
  /// その後の `.updateChanges` 閉鎖での誤復帰防止を守る。
  func testOverlaySwapReleasesSettingsAndProtectsBackgroundResult() throws {
    let dlGate = AsyncGate()
    let transport = makeCodexFakeACPTransport(downloadGate: dlGate)
    let prevFactory = HarnessAdapterHTTPTransportFactory.makeOverride
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    defer {
      dlGate.release()
      HarnessAdapterHTTPTransportFactory.makeOverride = prevFactory
    }

    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    wc.harnessAdapterCoordinator.fetchRegistry()
    pumpMain(until: { wc.harnessAdapterCoordinator.registrySnapshot != nil }, "registry 取得")
    wc.openHarnessAdapterSettings(focusing: .codex)
    wc.harnessAdapterCoordinator.install(kind: .codex)
    pumpMain(
      until: { dlGate.hasEntered && wc.harnessAdapterCoordinator.hasActiveOperations }, "導入進行中")

    // 別オーバーレイ差し替えで設定パレットを即時解放する。
    wc.showWorkspacePalette()
    XCTAssertEqual(wc.presentedOverlay, .workspacePalette)
    XCTAssertNil(wc.model.settingsPalette, "別オーバーレイ差し替えで settingsPalette を即時解放")

    // 裏で導入が完了して未確認結果が着地した後、別オーバーレイを閉じても未確認結果は消えない。
    dlGate.release()
    pumpMain(until: { !wc.harnessAdapterCoordinator.hasActiveOperations }, "裏導入完了")
    let expectedNotice = HarnessAdapterCoordinator.Notice.installed(
      HarnessSemVer(major: 0, minor: 10, patch: 0), autoRetried: false)
    XCTAssertEqual(wc.harnessAdapterCoordinator.noticeByKind[.codex], expectedNotice)

    wc.dismissPalette()
    XCTAssertEqual(
      wc.harnessAdapterCoordinator.noticeByKind[.codex], expectedNotice,
      "別オーバーレイ閉鎖で裏完了の未確認結果を誤消去しない")

    // 別オーバーレイ差し替え後に dismissPalette() を挟まず直接 .updateChanges を開閉しても旧設定パレットへ誤復帰しない。
    wc.openHarnessAdapterSettings(focusing: .codex)
    wc.showWorkspacePalette()
    XCTAssertNil(wc.model.settingsPalette)
    wc.updateState.markReady(.init(version: "9.9.9", notes: "notes", date: nil, size: 1))
    wc.showUpdateChanges()
    XCTAssertEqual(wc.presentedOverlay, .updateChanges)
    wc.dismissUpdateChanges()
    XCTAssertEqual(wc.presentedOverlay, .none, "解放済み設定パレットへ誤復帰しない")
  }

  /// 設定パレットから `.updateChanges` シートを往復しても、背面設定パレット・サブパレット・
  /// ライブ更新購読・`pendingAdapterRetryTab`（操作終了時含む）が保持されることを守る。
  func testUpdateChangesRoundTripPreservesSettingsSubpaletteAndPendingRetry() throws {
    let dlGate = AsyncGate()
    let shouldFail = LockedBox(true)
    let transport = makeCodexFakeACPTransport(
      downloadGate: dlGate, shouldFailDownload: shouldFail)
    let prevFactory = HarnessAdapterHTTPTransportFactory.makeOverride
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    defer {
      dlGate.release()
      HarnessAdapterHTTPTransportFactory.makeOverride = prevFactory
    }

    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.codex.rawValue
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let skillDir = URL(fileURLWithPath: repo.root)
      .appendingPathComponent(".orbe/skills/check", isDirectory: true)
    try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
    try Data("---\nname: check\ndescription: check\n---\nbody\n".utf8)
      .write(to: skillDir.appendingPathComponent("SKILL.md"))

    let opened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say update", selects: true))
    let sourceTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let sourceBody = try XCTUnwrap(sourceTab.harnessBody)
    pumpMain(
      until: {
        !sourceBody.isConnecting && sourceBody.connectFailure == .adapterNotInstalled(.codex)
      }, "codex 未導入停止")

    wc.harnessAdapterCoordinator.fetchRegistry()
    pumpMain(until: { wc.harnessAdapterCoordinator.registrySnapshot != nil }, "registry 取得")
    wc.openHarnessAdapterSettings(focusing: .codex, sourceTab: sourceTab)
    let palette = try XCTUnwrap(wc.model.settingsPalette)
    let ctrl = try XCTUnwrap(palette.activeSubpalette as? HarnessAdaptersSubpaletteController)

    wc.harnessAdapterCoordinator.install(kind: .codex)
    pumpMain(
      until: { dlGate.hasEntered && wc.harnessAdapterCoordinator.hasActiveOperations }, "導入進行中")

    wc.updateState.markReady(.init(version: "9.9.9", notes: "notes", date: nil, size: 1))
    wc.showUpdateChanges()
    XCTAssertEqual(wc.presentedOverlay, .updateChanges)
    XCTAssertTrue(wc.model.settingsPalette === palette, ".updateChanges 中は設定パレットを背面保持")
    XCTAssertTrue(palette.activeSubpalette === ctrl, ".updateChanges 中はサブパレットを解放しない")
    XCTAssertNotNil(wc.harnessAdapterCoordinator.onMilestoneChange, "ライブ更新購読を保持")

    // .updateChanges 滞在中に操作が失敗終了しても settingsPalette != nil のため pendingAdapterRetryTab を保持。
    dlGate.release()
    pumpMain(until: { !wc.harnessAdapterCoordinator.hasActiveOperations }, "背面失敗終了")
    XCTAssertTrue(wc.pendingAdapterRetryTab === sourceTab, ".updateChanges 中の操作終了で遷移元タブを保持")

    wc.dismissUpdateChanges()
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
    XCTAssertTrue(wc.model.settingsPalette === palette)
    XCTAssertTrue(ctrl.detailRows.contains(.errorBanner), "ライブ更新が維持されエラーバナーが反映済み")
    XCTAssertTrue(wc.pendingAdapterRetryTab === sourceTab)

    try assertInitialCatalogScanSurvivesUpdateChanges(in: wc)
  }

  private func assertInitialCatalogScanSurvivesUpdateChanges(in wc: WindowController) throws {
    // 開封直後の初期カタログ集計も .updateChanges 往復で破壊されず root 補足へ着地する。
    wc.dismissPalette()
    wc.showSettingsPalette()
    let freshPalette = try XCTUnwrap(wc.model.settingsPalette)
    wc.showUpdateChanges()
    wc.dismissUpdateChanges()
    XCTAssertTrue(wc.model.settingsPalette === freshPalette)
    pumpMain(
      until: { freshPalette.harnessSession?.catalogSummary.summary != nil },
      ".updateChanges 往復後も初期カタログ集計が完了する")
    let skillIdx = try XCTUnwrap(freshPalette.rootRowIndex(for: .subpalette(.harnessSkills)))
    XCTAssertEqual(freshPalette.render.rows[skillIdx].detail, "未信頼 1")
  }

  /// 設定パレット開封後にアクティブ workspace が別 WS へ切り替わっても、workspace スコープの
  /// `onApply` は開封時 WS へ適用され、切替先 WS への誤書込・誤自動再接続が起きないこと、
  /// および開封時 WS が削除済みなら無視されることを守る。
  func testSettingsPalettePinsOpeningWorkspaceOnWorkspaceApplyAndIgnoresDeleted() throws {
    let dirB = TestScratch.caseDir.appendingPathComponent("ws-pin-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.codex.rawValue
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

    let wsA = wc.workspaces[0]
    let wsB = wc.workspaces[1]
    wc.switchWorkspace(to: 1)
    let openedB = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 1, cwd: dirB.path, firstInput: "!say ws-b", selects: true))
    let bodyB = try XCTUnwrap(wc.controlResolveTab(openedB.tabId)?.harnessBody)
    pumpMain(
      until: { !bodyB.isConnecting && bodyB.connectFailure == .adapterNotInstalled(.codex) },
      "WS-B のハーネスタブが codex 未導入で停止")

    // WS-A で設定パレットを開き、表示中にアクティブ WS を WS-B へ切り替える。
    wc.switchWorkspace(to: 0)
    wc.showSettingsPalette()
    let palette = try XCTUnwrap(wc.model.settingsPalette)
    XCTAssertEqual(palette.workspaceId, wsA.id)
    wc.switchWorkspace(to: 1)
    XCTAssertTrue(wc.current === wsB)

    // clearError の基準もパレット表示中は開封時 WS-A に固定される（WS-B 変更では消えず WS-A 変更で消える）。
    let coord = wc.harnessAdapterCoordinator
    let cmd = fakeACPCommand(cliStyle: "codex")
    coord.applyPreviewState(errorByKind: [.codex: .httpError(statusCode: 500)])
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, nil), scope: .workspace, target: wsB)
    XCTAssertEqual(coord.errorByKind[.codex], .httpError(statusCode: 500))

    // パレットの workspace スコープ適用は WS-A へ保存され、WS-B へ誤適用・自動再接続しない。
    palette.onApply(SettingChange(SettingKeys.harnessAdapterCommandCodex, cmd), .workspace)
    nextTurn()
    XCTAssertNil(coord.errorByKind[.codex], "開封時 WS-A への保存でパレット表示中の操作エラーが消える")
    XCTAssertEqual(wsA.settingsOverride?[SettingKeys.harnessAdapterCommandCodex], cmd)
    XCTAssertNil(wsB.settingsOverride?[SettingKeys.harnessAdapterCommandCodex])
    XCTAssertEqual(bodyB.connectFailure, .adapterNotInstalled(.codex), "WS-B へ誤自動再接続しない")

    // WS-A 上書きあり・WS-B 上書きなしの状態でグローバル変更しても、基準は開封時 WS-A のためエラーは消えない。
    coord.applyPreviewState(errorByKind: [.codex: .httpError(statusCode: 502)])
    wc.applySetting(SettingChange(SettingKeys.harnessAdapterCommandCodex, cmd), scope: .global)
    XCTAssertEqual(coord.errorByKind[.codex], .httpError(statusCode: 502))

    // 開封時 WS-A 削除後は同じ onApply を呼んでも無視され、削除済み WS-A も WS-B も汚さない。
    wc.closeWorkspace(0, origin: .controlAPI)
    palette.onApply(SettingChange(SettingKeys.harnessAdapterCommandClaude, cmd), .workspace)
    XCTAssertNil(
      wsA.settingsOverride?[SettingKeys.harnessAdapterCommandClaude], "削除済み WS-A へ書き込まない")
    XCTAssertNil(wsB.settingsOverride?[SettingKeys.harnessAdapterCommandClaude])
  }

  /// `performCloseWorkspace` で削除対象 workspace に紐づく設定パレットが、前面表示中は閉鎖され、
  /// `.updateChanges` 背面保持中は前面シートを維持したまま解放され、いずれも未フラッシュ下書きが
  /// `deleteWorkspaceData` 後に孤児行として書き戻されないことを守る。
  func testCloseWorkspaceSettlesFrontAndBackgroundSettingsPaletteBeforeDeletingConfig() throws {
    let dirB = TestScratch.caseDir.appendingPathComponent("ws-close-b", isDirectory: true)
    let dirC = TestScratch.caseDir.appendingPathComponent("ws-close-c", isDirectory: true)
    let dirD = TestScratch.caseDir.appendingPathComponent("ws-close-d", isDirectory: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirC, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dirD, withIntermediateDirectories: true)
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "ws-a", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(name: "ws-b", rootPath: dirB.path, activeTab: 0, tabs: []),
      WorkspaceState(name: "ws-c", rootPath: dirC.path, activeTab: 0, tabs: []),
      WorkspaceState(name: "ws-d", rootPath: dirD.path, activeTab: 0, tabs: []),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // 1. 無関係な別 WS の削除では前面設定パレットを維持し、紐づく WS 削除時のみ清算・閉鎖する。
    let wsAId = wc.workspaces[0].id
    wc.showSettingsPalette()
    let pA = try XCTUnwrap(wc.model.settingsPalette)
    pA.openSubpalette(.harnessInstructions)
    let ctrlA = try XCTUnwrap(pA.activeSubpalette as? HarnessInstructionsSubpaletteController)
    ctrlA.editor.selectLayer(.workspace)
    ctrlA.editor.currentDraft = "orphan-front"

    wc.closeWorkspace(wc.workspaces.count - 1, origin: .controlAPI)
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette, "無関係な別 WS 削除では設定パレットを閉じない")
    XCTAssertTrue(wc.model.settingsPalette === pA)

    wc.closeWorkspace(0, origin: .controlAPI)
    XCTAssertEqual(wc.presentedOverlay, .none, "削除対象 WS に紐づく前面設定パレットを閉じる")
    XCTAssertNil(wc.model.settingsPalette)

    // 2. .updateChanges 背面保持中に制御 API で削除 → 前面シートは維持、背面設定パレットのみ解放。
    let wsBIndex = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "ws-b" })
    let wsBId = wc.workspaces[wsBIndex].id
    wc.switchWorkspace(to: wsBIndex)
    wc.showSettingsPalette()
    let pB = try XCTUnwrap(wc.model.settingsPalette)
    pB.openSubpalette(.harnessInstructions)
    let ctrlB = try XCTUnwrap(pB.activeSubpalette as? HarnessInstructionsSubpaletteController)
    ctrlB.editor.selectLayer(.workspace)
    ctrlB.editor.currentDraft = "orphan-bg"
    wc.updateState.markReady(.init(version: "9.9.9", notes: "notes", date: nil, size: 1))
    wc.showUpdateChanges()

    wc.closeWorkspace(wsBIndex, origin: .controlAPI)
    XCTAssertEqual(wc.presentedOverlay, .updateChanges, "前面の .updateChanges シートは閉じない")
    XCTAssertNil(wc.model.settingsPalette, "背面保持していた設定パレットは即時解放する")
    wc.dismissUpdateChanges()
    XCTAssertEqual(wc.presentedOverlay, .none, "解放済み設定パレットへ誤復帰しない")

    // デバウンス経過後も削除済み WS 2 件の孤児行が書き戻されていないことを確認する。
    XCTAssertTrue(
      holds(for: HarnessInstructionsEditorModel.debounceDelay + 0.1) {
        wc.harnessConfigStore.instruction(scope: .workspace(wsAId)) == nil
          && wc.harnessConfigStore.instruction(scope: .workspace(wsBId)) == nil
      },
      "デバウンス経過後も削除済み WS の孤児行が書き戻されない")
  }

  /// アクティブ workspace にカスタムコマンド上書きがある状態でのグローバル変更では
  /// `errorByKind` をクリアせず、上書き解除後のグローバル変更でのみクリアすることを守る。
  func testGlobalCustomCommandDoesNotClearErrorWhenActiveWorkspaceOverridesIt() throws {
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let coord = wc.harnessAdapterCoordinator
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[0])
    coord.applyPreviewState(errorByKind: [.claude: .httpError(statusCode: 500)])

    // アクティブ WS 上書きがあるためグローバル保存・解除とも実効設定に効かずエラーは残る。
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .global)
    XCTAssertEqual(coord.errorByKind[.claude], .httpError(statusCode: 500))
    wc.applySetting(SettingChange(SettingKeys.harnessAdapterCommandClaude, nil), scope: .global)
    XCTAssertEqual(coord.errorByKind[.claude], .httpError(statusCode: 500))

    // WS 上書きを解除した後のグローバル保存は実効設定に効くためクリアされる。
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, nil),
      scope: .workspace, target: wc.workspaces[0])
    coord.applyPreviewState(errorByKind: [.claude: .httpError(statusCode: 502)])
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .global)
    XCTAssertNil(coord.errorByKind[.claude])
  }

  /// 管理導入物破損（`.adapterSetupRequired`）で停止した `.fresh`・`.saved` タブが、
  /// 設定遷移後の修復（カスタムコマンド設定）で自動再接続することを守る。
  func testAdapterSetupRequiredAutoRetriesForFreshAndSavedTabs() throws {
    let claudeDir = try harnessAdaptersFolder().appendingPathComponent("claude", isDirectory: true)
    try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
    try Data("{broken".utf8).write(to: claudeDir.appendingPathComponent("current.json"))

    let savedId = UUID()
    seedSavedConversation(id: savedId, cwd: repo.root, kind: .claude)

    let wc = try restoreWorkspaces([
      WorkspaceState(
        name: "main", rootPath: repo.root, activeTab: 0,
        tabs: [.terminal(cwd: repo.root), .harness(cwd: repo.root, conversationId: savedId)])
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: "修復後送信"))
    let freshTab = try XCTUnwrap(wc.current.tabs.first { $0.id == opened.tabId })
    let freshBody = try XCTUnwrap(freshTab.harnessBody)
    pumpMain(
      until: {
        if case .adapterSetupRequired(let error) = freshBody.connectFailure,
          error.focusKind == .claude
        {
          return !freshBody.isConnecting
        }
        return false
      }, ".fresh で破損管理導入エラーが .adapterSetupRequired へ着地")
    XCTAssertNil(freshBody.pendingFirstInput)
    XCTAssertEqual(
      freshBody.hostView.streamModel?.composer.draft, "修復後送信", "失敗した初回入力は入力欄へ戻す")

    let savedTab = wc.current.tabs[1]
    let savedBody = try XCTUnwrap(savedTab.harnessBody)
    wc.select(.tab(savedTab))
    pumpMain(
      until: {
        if case .adapterSetupRequired(let error) = savedBody.connectFailure,
          error.focusKind == .claude
        {
          return !savedBody.isConnecting
        }
        return false
      }, ".saved で破損管理導入エラーが .adapterSetupRequired へ着地")

    wc.openHarnessAdapterSettings(focusing: .claude, sourceTab: freshTab)
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[0])
    pumpMain(
      until: {
        if case .live = freshBody.binding, case .live = savedBody.binding {
          return freshBody.pendingFirstInput == nil
            && freshBody.hostView.streamModel?.composer.draft == ""
        }
        return false
      }, "修復後に .fresh（入力欄の初回入力の自動送信含む）と .saved が自動再接続")
  }
}
