import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  func testBackgroundInstallCompletionRetriesPendingSourceTabOnly() throws {
    try breakManagedCodexAdapter()
    let dlGate = AsyncGate()
    let transport = try makeCodexFakeACPTransport(downloadGate: dlGate)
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
      wc.session.finalizeHarnessForTermination()
    }

    let termTab = wc.current.tabs[0]
    let unrelated = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say unrelated", selection: .unselected))
    let source = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say pending-tab", selection: .tab))
    let unrelatedTab = try XCTUnwrap(wc.session.controlResolveTab(unrelated.tabId))
    let sourceTab = try XCTUnwrap(wc.session.controlResolveTab(source.tabId))
    let unrelatedBody = try XCTUnwrap(unrelatedTab.harnessBody)
    let sourceBody = try XCTUnwrap(sourceTab.harnessBody)
    waitForAdapterSetupRequired(body: unrelatedBody, kind: .codex, "無関係なタブが導入物の破損で停止")
    waitForAdapterSetupRequired(body: sourceBody, kind: .codex, "遷移元タブが導入物の破損で停止")

    startCodexInstallFromSettings(wc, sourceTab: sourceTab, downloadGate: dlGate)

    wc.dismissPalette()
    XCTAssertTrue(wc.session.pendingAdapterRetryTab === sourceTab, "進行中操作ありの閉鎖では遷移元タブを保持")
    wc.session.select(.tab(termTab))
    XCTAssertTrue(wc.activeTab === termTab, "前提: pendingAdapterRetryTab !== activeTab")

    dlGate.release()
    pumpMain(
      until: {
        guard case .live(let hub) = sourceBody.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      }, "修復の完了で背景の遷移元タブのみ自動再接続し初回入力を送信")
    guard case .live(let hub) = sourceBody.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("pending-tab"))
    XCTAssertNil(wc.session.pendingAdapterRetryTab, "自動再接続後に pendingAdapterRetryTab を消費クリア")
    XCTAssertFalse(unrelatedBody.isConnecting, "無関係な他タブは自動再接続しない")
    XCTAssertNil(unrelatedBody.connectFailure, "無関係な他タブも失敗の原因が解消すればドラフトへ戻る")
    XCTAssertEqual(
      wc.harnessHost(of: unrelatedBody)?.streamModel?.composer.draft, "!say unrelated", "送らずに入力欄へ残す"
    )
    XCTAssertTrue(wc.activeTab === termTab)
  }

  func testClosedOperationFailureClearsPendingRetry() throws {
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
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
      ],
      manualAgent: .codex)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }

    let termTab = wc.current.tabs[0]
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say stale", selection: .tab))
    let sourceTab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let sourceBody = try XCTUnwrap(sourceTab.harnessBody)
    waitForAdapterSetupRequired(body: sourceBody, kind: .codex, "導入物の破損で停止")

    wc.harnessAdapterCoordinator.fetchRegistry()
    pumpMain(until: { wc.harnessAdapterCoordinator.registrySnapshot != nil }, "registry 取得")
    wc.openHarnessAdapterSettings(focusing: .codex, sourceTab: sourceTab)
    wc.harnessAdapterCoordinator.install(kind: .codex)
    pumpMain(
      until: { dlGate.hasEntered && wc.harnessAdapterCoordinator.hasActiveOperations }, "導入進行中")

    wc.dismissPalette()
    XCTAssertTrue(wc.session.pendingAdapterRetryTab === sourceTab)
    wc.session.select(.tab(termTab))

    wc.showSettingsPalette()
    XCTAssertTrue(wc.session.pendingAdapterRetryTab === sourceTab, "進行中操作ありなら ⌘, でも保持")
    wc.dismissPalette()

    dlGate.release()
    pumpMain(until: { !wc.harnessAdapterCoordinator.hasActiveOperations }, "閉鎖中操作が 0 件へ戻る")
    XCTAssertNil(wc.session.pendingAdapterRetryTab, "閉鎖中の操作終了で onOperationsBecameIdle がクリア")

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .global)
    nextTurn()
    XCTAssertFalse(sourceBody.isConnecting, "クリア後の設定変更で背景タブが誤再接続しない")
    XCTAssertNil(sourceBody.connectFailure, "失敗の原因が解消したのでドラフトへ戻る")
    XCTAssertEqual(
      wc.harnessHost(of: sourceBody)?.streamModel?.composer.draft, "!say stale", "背景タブの初回入力が誤送信されない"
    )
  }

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
