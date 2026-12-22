import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` の遷移元タブ（`pendingAdapterRetryTab`）の寿命（進行中閉鎖後の別タブ移動時再接続・
/// 進行中に通常の `⌘,` で開いた時の保持・閉鎖中失敗時の `onOperationsBecameIdle` クリア）を守る。
///
/// 壊れると何が起きるか: 閉鎖中の失敗後も古い遷移元タブが残り続け、後刻の別の設定変更で背景タブが
/// 勝手に接続・初回入力送信される、または進行中閉鎖後の遷移元タブ再接続が取りこぼされる。
extension WindowControllerHarnessAdapterTests {
  /// 進行中導入がある状態でパレットを閉じて別タブへ移動しても遷移元タブが保持され、
  /// 導入完了時に遷移元タブ（`pendingAdapterRetryTab !== activeTab`）のみ自動再接続され消費クリアされる。
  func testBackgroundInstallCompletionRetriesPendingSourceTabOnly() throws {
    let dlGate = AsyncGate()
    let transport = makeCodexFakeACPTransport(downloadGate: dlGate)
    let prevFactory = HarnessAdapterHTTPTransportFactory.makeOverride
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    defer {
      dlGate.release()
      HarnessAdapterHTTPTransportFactory.makeOverride = prevFactory
    }

    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
      ],
      manualAgent: .codex)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let termTab = wc.current.tabs[0]
    let unrelated = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say unrelated", selects: false))
    let source = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say pending-tab", selects: true))
    let unrelatedTab = try XCTUnwrap(wc.controlResolveTab(unrelated.tabId))
    let sourceTab = try XCTUnwrap(wc.controlResolveTab(source.tabId))
    let unrelatedBody = try XCTUnwrap(unrelatedTab.harnessBody)
    let sourceBody = try XCTUnwrap(sourceTab.harnessBody)
    pumpMain(
      until: {
        !unrelatedBody.isConnecting && !sourceBody.isConnecting
          && unrelatedBody.connectFailure == .adapterNotInstalled(.codex)
          && sourceBody.connectFailure == .adapterNotInstalled(.codex)
      }, "両ハーネスタブとも codex 未導入で停止")

    startCodexInstallFromSettings(wc, sourceTab: sourceTab, downloadGate: dlGate)

    // 進行中にパレットを閉じて別タブ（端末）へ移動しても pendingAdapterRetryTab は保持される。
    wc.dismissPalette()
    XCTAssertTrue(wc.pendingAdapterRetryTab === sourceTab, "進行中操作ありの閉鎖では遷移元タブを保持")
    wc.select(.tab(termTab))
    XCTAssertTrue(wc.activeTab === termTab, "前提: pendingAdapterRetryTab !== activeTab")

    dlGate.release()
    pumpMain(
      until: {
        guard case .live(let hub) = sourceBody.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      }, "導入完了で背景の遷移元タブのみ自動再接続し初回入力を送信")
    guard case .live(let hub) = sourceBody.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("pending-tab"))
    XCTAssertNil(wc.pendingAdapterRetryTab, "自動再接続後に pendingAdapterRetryTab を消費クリア")
    XCTAssertFalse(unrelatedBody.isConnecting, "無関係な他タブは自動再接続しない")
    XCTAssertNil(unrelatedBody.connectFailure, "無関係な他タブも失敗の原因が解消すればドラフトへ戻る")
    XCTAssertEqual(
      unrelatedBody.hostView.streamModel?.composer.draft, "!say unrelated", "送らずに入力欄へ残す")
    XCTAssertTrue(wc.activeTab === termTab)
  }

  /// 閉鎖中継続の操作が失敗で 0 件になった時点で `onOperationsBecameIdle` が
  /// `pendingAdapterRetryTab` をクリアし、後続の設定変更で背景タブが誤再接続されないことを守る。
  func testClosedOperationFailureClearsPendingRetry() throws {
    let dlGate = AsyncGate()
    let transport = makeCodexFakeACPTransport(
      downloadGate: dlGate, shouldFailDownload: LockedBox(true))
    let prevFactory = HarnessAdapterHTTPTransportFactory.makeOverride
    HarnessAdapterHTTPTransportFactory.makeOverride = { transport }
    defer {
      dlGate.release()
      HarnessAdapterHTTPTransportFactory.makeOverride = prevFactory
    }

    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
      ],
      manualAgent: .codex)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let termTab = wc.current.tabs[0]
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say stale", selects: true))
    let sourceTab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let sourceBody = try XCTUnwrap(sourceTab.harnessBody)
    pumpMain(
      until: {
        !sourceBody.isConnecting && sourceBody.connectFailure == .adapterNotInstalled(.codex)
      },
      "codex 未導入停止")

    wc.harnessAdapterCoordinator.fetchRegistry()
    pumpMain(until: { wc.harnessAdapterCoordinator.registrySnapshot != nil }, "registry 取得")
    wc.openHarnessAdapterSettings(focusing: .codex, sourceTab: sourceTab)
    wc.harnessAdapterCoordinator.install(kind: .codex)
    pumpMain(
      until: { dlGate.hasEntered && wc.harnessAdapterCoordinator.hasActiveOperations }, "導入進行中")

    wc.dismissPalette()
    XCTAssertTrue(wc.pendingAdapterRetryTab === sourceTab)
    wc.select(.tab(termTab))

    // 進行中に通常 ⌘, で開き直しても操作中は保持され、閉じたまま失敗で 0 件になるとクリア。
    wc.showSettingsPalette()
    XCTAssertTrue(wc.pendingAdapterRetryTab === sourceTab, "進行中操作ありなら ⌘, でも保持")
    wc.dismissPalette()

    dlGate.release()
    pumpMain(until: { !wc.harnessAdapterCoordinator.hasActiveOperations }, "閉鎖中操作が 0 件へ戻る")
    XCTAssertNil(wc.pendingAdapterRetryTab, "閉鎖中の操作終了で onOperationsBecameIdle がクリア")

    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .global)
    nextTurn()
    XCTAssertFalse(sourceBody.isConnecting, "クリア後の設定変更で背景タブが誤再接続しない")
    XCTAssertNil(sourceBody.connectFailure, "失敗の原因が解消したのでドラフトへ戻る")
    XCTAssertEqual(
      sourceBody.hostView.streamModel?.composer.draft, "!say stale", "背景タブの初回入力が誤送信されない")
  }

  /// 遷移元タブからアダプタ設定を開き、codex の導入をダウンロード待ちの進行中状態まで進める。
  private func startCodexInstallFromSettings(
    _ wc: WindowController, sourceTab: WorkspaceTab, downloadGate: AsyncGate
  ) {
    wc.openHarnessAdapterSettings(focusing: .codex, sourceTab: sourceTab)
    wc.harnessAdapterCoordinator.fetchRegistry()
    pumpMain(until: { wc.harnessAdapterCoordinator.registrySnapshot != nil }, "registry 取得")
    wc.harnessAdapterCoordinator.install(kind: .codex)
    pumpMain(
      until: { downloadGate.hasEntered && wc.harnessAdapterCoordinator.hasActiveOperations },
      "導入進行中")
  }
}
