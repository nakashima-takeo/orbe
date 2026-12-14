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

    // 別オーバーレイ差し替え後に .updateChanges を開閉しても旧設定パレットへ誤復帰しない。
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

    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil, selects: true))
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
  }
}
