import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  func testOverlaySwapReleasesSettingsAndProtectsBackgroundResult() throws {
    let dlGate = AsyncGate()
    let transport = try makeCodexFakeACPTransport(downloadGate: dlGate)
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
      wc.session.finalizeHarnessForTermination()
    }

    wc.harnessAdapterCoordinator.fetchRegistry()
    pumpMain(until: { wc.harnessAdapterCoordinator.registrySnapshot != nil }, "registry 取得")
    wc.openHarnessAdapterSettings(focusing: .codex)
    wc.harnessAdapterCoordinator.install(kind: .codex)
    pumpMain(
      until: { dlGate.hasEntered && wc.harnessAdapterCoordinator.hasActiveOperations }, "導入進行中")

    wc.showWorkspacePalette()
    XCTAssertEqual(wc.presentedOverlay, .workspacePalette)
    XCTAssertNil(wc.model.settingsPalette, "別オーバーレイ差し替えで settingsPalette を即時解放")

    dlGate.release()
    pumpMain(until: { !wc.harnessAdapterCoordinator.hasActiveOperations }, "裏導入完了")
    let expectedNotice = HarnessAdapterCoordinator.Notice.installed(
      HarnessSemVer(major: 0, minor: 10, patch: 0), autoRetried: false)
    XCTAssertEqual(wc.harnessAdapterCoordinator.noticeByKind[.codex], expectedNotice)

    wc.dismissPalette()
    XCTAssertEqual(
      wc.harnessAdapterCoordinator.noticeByKind[.codex], expectedNotice,
      "別オーバーレイ閉鎖で裏完了の未確認結果を誤消去しない")

    wc.openHarnessAdapterSettings(focusing: .codex)
    wc.showWorkspacePalette()
    XCTAssertNil(wc.model.settingsPalette)
    wc.updateState.markReady(.init(version: "9.9.9", notes: "notes", date: nil, size: 1))
    wc.showUpdateChanges()
    XCTAssertEqual(wc.presentedOverlay, .updateChanges)
    wc.dismissUpdateChanges()
    XCTAssertEqual(wc.presentedOverlay, .none, "解放済み設定パレットへ誤復帰しない")
  }

  func testUpdateChangesRoundTripPreservesSettingsSubpaletteAndPendingRetry() throws {
    try breakManagedCodexAdapter()
    let dlGate = AsyncGate()
    let transport = try makeCodexFakeACPTransport(downloadGate: dlGate, shouldFailDownload: true)
    let prevFactory = HarnessAdapterHTTPTransportFactory.makeOverride
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    defer {
      dlGate.release()
      HarnessAdapterHTTPTransportFactory.makeOverride = prevFactory
    }

    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      manualAgent: .codex)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say update", selection: .tab))
    let sourceTab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let sourceBody = try XCTUnwrap(sourceTab.harnessBody)
    waitForAdapterSetupRequired(body: sourceBody, kind: .codex, "導入物の破損で停止")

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

    dlGate.release()
    pumpMain(until: { !wc.harnessAdapterCoordinator.hasActiveOperations }, "背面失敗終了")
    XCTAssertTrue(wc.session.pendingAdapterRetryTab === sourceTab, ".updateChanges 中の操作終了で遷移元タブを保持")

    wc.dismissUpdateChanges()
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
    XCTAssertTrue(wc.model.settingsPalette === palette)
    XCTAssertTrue(ctrl.detailRows.contains(.errorBanner), "ライブ更新が維持されエラーバナーが反映済み")
    XCTAssertTrue(wc.session.pendingAdapterRetryTab === sourceTab)
  }

  func testSettingsPalettePinsOpeningWorkspaceOnWorkspaceApplyAndIgnoresDeleted() throws {
    let dirB = TestScratch.caseDir.appendingPathComponent("ws-pin-b", isDirectory: true)
    try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(name: "ws-a", rootPath: repo.root, activeTab: 0, tabs: []),
        WorkspaceState(name: "ws-b", rootPath: dirB.path, activeTab: 0, tabs: []),
      ],
      manualAgent: .codex)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let wsA = wc.workspaces[0]
    let wsB = wc.workspaces[1]
    wc.session.switchWorkspace(to: 1)
    let openedB = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 1, cwd: dirB.path, firstInput: "!say ws-b", selection: .tab))
    let bodyB = try XCTUnwrap(wc.session.controlResolveTab(openedB.tabId)?.harnessBody)
    pumpMain(
      until: { !bodyB.isConnecting && bodyB.connectFailure == .adapterNotInstalled(.codex) },
      "WS-B のハーネスタブが codex 未導入で停止")

    wc.session.switchWorkspace(to: 0)
    wc.showSettingsPalette()
    let palette = try XCTUnwrap(wc.model.settingsPalette)
    XCTAssertEqual(palette.workspaceId, wsA.id)
    wc.session.switchWorkspace(to: 1)
    XCTAssertTrue(wc.current === wsB)

    let coord = wc.harnessAdapterCoordinator
    let cmd = fakeACPCommand(cliStyle: "codex")
    coord.applyPreviewState(errorByKind: [.codex: .httpError(statusCode: 500)])
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, nil), scope: .workspace, target: wsB)
    XCTAssertEqual(coord.errorByKind[.codex], .httpError(statusCode: 500))

    palette.onApply(SettingChange(SettingKeys.harnessAdapterCommandCodex, cmd), .workspace)
    nextTurn()
    XCTAssertNil(coord.errorByKind[.codex], "開封時 WS-A への保存でパレット表示中の操作エラーが消える")
    XCTAssertEqual(wsA.settingsOverride?[SettingKeys.harnessAdapterCommandCodex], cmd)
    XCTAssertNil(wsB.settingsOverride?[SettingKeys.harnessAdapterCommandCodex])
    XCTAssertEqual(bodyB.connectFailure, .adapterNotInstalled(.codex), "WS-B へ誤自動再接続しない")

    coord.applyPreviewState(errorByKind: [.codex: .httpError(statusCode: 502)])
    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, cmd), scope: .global)
    XCTAssertEqual(coord.errorByKind[.codex], .httpError(statusCode: 502))

    wc.session.closeWorkspace(0, origin: .controlAPI)
    palette.onApply(SettingChange(SettingKeys.harnessAdapterCommandClaude, cmd), .workspace)
    XCTAssertNil(
      wsA.settingsOverride?[SettingKeys.harnessAdapterCommandClaude], "削除済み WS-A へ書き込まない")
    XCTAssertNil(wsB.settingsOverride?[SettingKeys.harnessAdapterCommandClaude])
  }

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
      wc.session.finalizeHarnessForTermination()
    }

    let wsAId = wc.workspaces[0].id
    wc.showSettingsPalette()
    let pA = try XCTUnwrap(wc.model.settingsPalette)
    pA.openSubpalette(.harnessInstructions)
    let ctrlA = try XCTUnwrap(pA.activeSubpalette as? HarnessInstructionsSubpaletteController)
    ctrlA.editor.selectLayer(.workspace)
    ctrlA.editor.currentDraft = "orphan-front"

    wc.session.closeWorkspace(wc.workspaces.count - 1, origin: .controlAPI)
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette, "無関係な別 WS 削除では設定パレットを閉じない")
    XCTAssertTrue(wc.model.settingsPalette === pA)

    wc.session.closeWorkspace(0, origin: .controlAPI)
    XCTAssertEqual(wc.presentedOverlay, .none, "削除対象 WS に紐づく前面設定パレットを閉じる")
    XCTAssertNil(wc.model.settingsPalette)

    let wsBIndex = try XCTUnwrap(wc.workspaces.firstIndex { $0.name == "ws-b" })
    let wsBId = wc.workspaces[wsBIndex].id
    wc.session.switchWorkspace(to: wsBIndex)
    wc.showSettingsPalette()
    let pB = try XCTUnwrap(wc.model.settingsPalette)
    pB.openSubpalette(.harnessInstructions)
    let ctrlB = try XCTUnwrap(pB.activeSubpalette as? HarnessInstructionsSubpaletteController)
    ctrlB.editor.selectLayer(.workspace)
    ctrlB.editor.currentDraft = "orphan-bg"
    wc.updateState.markReady(.init(version: "9.9.9", notes: "notes", date: nil, size: 1))
    wc.showUpdateChanges()

    wc.session.closeWorkspace(wsBIndex, origin: .controlAPI)
    XCTAssertEqual(wc.presentedOverlay, .updateChanges, "前面の .updateChanges シートは閉じない")
    XCTAssertNil(wc.model.settingsPalette, "背面保持していた設定パレットは即時解放する")
    wc.dismissUpdateChanges()
    XCTAssertEqual(wc.presentedOverlay, .none, "解放済み設定パレットへ誤復帰しない")

    XCTAssertTrue(
      holds(for: HarnessInstructionsEditorModel.debounceDelay + 0.1) {
        wc.harnessConfigStore.instruction(scope: .workspace(wsAId)) == nil
          && wc.harnessConfigStore.instruction(scope: .workspace(wsBId)) == nil
      },
      "デバウンス経過後も削除済み WS の孤児行が書き戻されない")
  }
}
