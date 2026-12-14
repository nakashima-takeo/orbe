import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// `WindowController` の遷移元タブ（`pendingAdapterRetryTab`）有効寿命（進行中閉鎖後の別タブ移動時再接続・
/// オーバーレイ差し替えクリア・通常 `⌘,` 開封クリア・閉鎖中失敗／キャンセル時の `onOperationsBecameIdle` クリア）、
/// `harness-default-agent` 変更／`nil` 自動復帰による `.fresh` 自動再接続正系、およびカスタムコマンド保存・解除による
/// `errorByKind` クリアを守る。
///
/// 壊れると何が起きるか: パレット閉鎖・失敗・キャンセル後も古い遷移元タブが残り続け後刻の別設定変更で背景タブが
/// 勝手に接続・初回入力送信される、`harness-default-agent` 切替や進行中閉鎖後の遷移元タブ再接続が取りこぼされる、
/// またはカスタムコマンドで解決したのに一覧・詳細の過去操作エラーが消えない。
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

    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.codex.rawValue
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
      ],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let termTab = wc.current.tabs[0]
    let unrelated = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil, selects: false))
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

    wc.openHarnessAdapterSettings(focusing: .codex, sourceTab: sourceTab)
    wc.harnessAdapterCoordinator.fetchRegistry()
    pumpMain(until: { wc.harnessAdapterCoordinator.registrySnapshot != nil }, "registry 取得")
    wc.harnessAdapterCoordinator.install(kind: .codex)
    pumpMain(
      until: { dlGate.hasEntered && wc.harnessAdapterCoordinator.hasActiveOperations }, "導入進行中")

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
    XCTAssertEqual(
      unrelatedBody.connectFailure, .adapterNotInstalled(.codex), "無関係な他タブは自動再接続しない")
    XCTAssertTrue(wc.activeTab === termTab)
  }

  /// `harness-default-agent` を解決可能な別 CLI へ変更したとき、および `nil` 自動へ戻したときに
  /// `.fresh(failure: .adapterNotInstalled)` タブが自動再接続する正系パスを守る。
  func testDefaultAgentChangeAndResetToAutoTriggersFreshAutoRetry() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.codex.rawValue
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand(cliStyle: "claude")
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])],
      global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    // 1. 解決可能な別 CLI（claude）へ明示切替すると .fresh タブが自動再接続する。
    let firstOpened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil, selects: true))
    let firstBody = try XCTUnwrap(wc.controlResolveTab(firstOpened.tabId)?.harnessBody)
    pumpMain(
      until: {
        !firstBody.isConnecting && firstBody.connectFailure == .adapterNotInstalled(.codex)
      },
      "1 本目が codex 未導入で停止")

    wc.applySetting(SettingChange(SettingKeys.harnessDefaultAgent, "claude"), scope: .global)
    pumpMain(
      until: {
        if case .live = firstBody.binding { return true }
        return false
      }, "解決可能な別 CLI への既定変更で .fresh タブが自動再接続")

    // 2. 再び未導入 CLI（codex）で停止させた後、nil 自動へ戻すと自動解決先 claude で自動再接続する。
    wc.applySetting(SettingChange(SettingKeys.harnessDefaultAgent, "codex"), scope: .global)
    let secondOpened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil, selects: true))
    let secondBody = try XCTUnwrap(wc.controlResolveTab(secondOpened.tabId)?.harnessBody)
    pumpMain(
      until: {
        !secondBody.isConnecting && secondBody.connectFailure == .adapterNotInstalled(.codex)
      }, "2 本目が codex 未導入で停止")

    wc.applySetting(SettingChange(SettingKeys.harnessDefaultAgent, nil), scope: .global)
    pumpMain(
      until: {
        if case .live = secondBody.binding { return true }
        return false
      }, "nil 自動復帰で自動解決可能な claude へ .fresh タブが自動再接続")
  }

  /// `pendingAdapterRetryTab` の有効寿命のうち、進行中操作 0 件時の別オーバーレイ差し替えと
  /// 通常 `⌘,`（`showSettingsPalette()`）開封でのクリアを守る。
  func testPendingRetryClearsOnOverlaySwapAndNormalShowSettings() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessDefaultAgent] = HarnessAgentKind.codex.rawValue
    let wc = try restoreWorkspaces(
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
      ],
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
      },
      "codex 未導入停止")

    // 経路 1: 進行中操作 0 件で別オーバーレイへ差し替えると overlayDidChange でクリアされる。
    wc.openHarnessAdapterSettings(focusing: .codex, sourceTab: sourceTab)
    XCTAssertTrue(wc.pendingAdapterRetryTab === sourceTab)
    wc.showWorkspacePalette()
    XCTAssertNil(wc.pendingAdapterRetryTab, "別オーバーレイ差し替えで遷移元タブをクリア")
    wc.dismissPalette()

    // 経路 3: 通常 ⌘, showSettingsPalette() 開封時に進行中操作 0 件ならクリアされる。
    wc.pendingAdapterRetryTab = sourceTab
    wc.showSettingsPalette()
    XCTAssertNil(wc.pendingAdapterRetryTab, "通常 ⌘, 開封時に進行中操作 0 件ならクリア")
    wc.dismissPalette()
  }

  /// 閉鎖中継続の操作が失敗で 0 件になった時点で `onOperationsBecameIdle` が
  /// `pendingAdapterRetryTab` をクリアし、後続の設定変更で背景タブが誤再接続されないことを守る。
  func testClosedOperationFailureClearsPendingRetry() throws {
    try verifyClosedOperationIdleCase(cancelInsteadOfFail: false)
  }

  /// 閉鎖中継続の操作がキャンセルで 0 件になった時点で `onOperationsBecameIdle` が
  /// `pendingAdapterRetryTab` をクリアし、後続の設定変更で背景タブが誤再接続されないことを守る。
  func testClosedOperationCancelClearsPendingRetry() throws {
    try verifyClosedOperationIdleCase(cancelInsteadOfFail: true)
  }

  private func verifyClosedOperationIdleCase(cancelInsteadOfFail: Bool) throws {
    let dlGate = AsyncGate()
    let shouldFail = LockedBox(!cancelInsteadOfFail)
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
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
      ],
      global: global)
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

    // 進行中に通常 ⌘, で開き直しても操作中は保持され、閉じたまま失敗／キャンセルで 0 件になるとクリア。
    wc.showSettingsPalette()
    XCTAssertTrue(wc.pendingAdapterRetryTab === sourceTab, "進行中操作ありなら ⌘, でも保持")
    wc.dismissPalette()

    if cancelInsteadOfFail {
      wc.harnessAdapterCoordinator.cancel(kind: .codex)
    }
    dlGate.release()
    pumpMain(until: { !wc.harnessAdapterCoordinator.hasActiveOperations }, "閉鎖中操作が 0 件へ戻る")
    XCTAssertNil(wc.pendingAdapterRetryTab, "閉鎖中の操作終了で onOperationsBecameIdle がクリア")

    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .global)
    nextTurn()
    XCTAssertFalse(sourceBody.isConnecting, "クリア後の設定変更で背景タブが誤再接続しない")
    XCTAssertEqual(sourceBody.connectFailure, .adapterNotInstalled(.codex))
    XCTAssertNotNil(sourceBody.pendingFirstInput, "背景タブの初回入力が誤送信されない")
  }

  /// パレット開中（`model.overlay == .settingsPalette`）に操作が失敗で 0 件になっても、
  /// `onOperationsBecameIdle` ガードが `pendingAdapterRetryTab === sourceTab` を保持する対の検証。
  func testOpenPaletteOperationFailurePreservesPendingRetry() throws {
    try verifyOpenPaletteOperationIdlePreservesPendingRetry(cancelInsteadOfFail: false)
  }

  /// パレット開中（`model.overlay == .settingsPalette`）に操作がキャンセルで 0 件になっても、
  /// `onOperationsBecameIdle` ガードが `pendingAdapterRetryTab === sourceTab` を保持する対の検証。
  func testOpenPaletteOperationCancelPreservesPendingRetry() throws {
    try verifyOpenPaletteOperationIdlePreservesPendingRetry(cancelInsteadOfFail: true)
  }

  private func verifyOpenPaletteOperationIdlePreservesPendingRetry(
    cancelInsteadOfFail: Bool
  ) throws {
    let dlGate = AsyncGate()
    let shouldFail = LockedBox(!cancelInsteadOfFail)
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
      [
        WorkspaceState(
          name: "main", rootPath: repo.root, activeTab: 0, tabs: [.terminal(cwd: repo.root)])
      ],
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
    wc.harnessAdapterCoordinator.install(kind: .codex)
    pumpMain(
      until: { dlGate.hasEntered && wc.harnessAdapterCoordinator.hasActiveOperations }, "導入進行中")

    if cancelInsteadOfFail {
      wc.harnessAdapterCoordinator.cancel(kind: .codex)
    }
    dlGate.release()
    pumpMain(until: { !wc.harnessAdapterCoordinator.hasActiveOperations }, "開中操作が 0 件へ戻る")
    XCTAssertEqual(wc.presentedOverlay, .settingsPalette)
    XCTAssertTrue(
      wc.pendingAdapterRetryTab === sourceTab,
      "パレット開中は失敗／キャンセルで操作 0 件になっても pendingAdapterRetryTab を保持")
    if cancelInsteadOfFail {
      XCTAssertEqual(wc.harnessAdapterCoordinator.noticeByKind[.codex], .cancelled)
    } else {
      XCTAssertEqual(
        wc.harnessAdapterCoordinator.errorByKind[.codex], .httpError(statusCode: 500))
    }
  }

  /// `applySetting` でアクティブ workspace に効くカスタムコマンドを保存・解除すると対象 CLI のみ
  /// `errorByKind` がクリアされ `onMilestoneChange` が存在時のみ 1 回発火し、`harnessDefaultAgent` 変更や
  /// 非アクティブ workspace 対象変更ではアクティブ面の `errorByKind` を消さないことを守る。
  func testApplySettingCustomCommandClearsCoordinatorErrorForTargetKindOnly() throws {
    let otherDir = TestScratch.caseDir.appendingPathComponent("ws-err-other", isDirectory: true)
    try FileManager.default.createDirectory(at: otherDir, withIntermediateDirectories: true)
    let wc = try restoreWorkspaces([
      WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: []),
      WorkspaceState(name: "other", rootPath: otherDir.path, activeTab: 0, tabs: []),
    ])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }

    let coord = wc.harnessAdapterCoordinator
    var milestones = 0
    coord.onMilestoneChange = { milestones += 1 }
    let seedErrors: ([HarnessAgentKind: HarnessAdapterError]) -> Void = { errors in
      coord.applyPreviewState(errorByKind: errors)
      milestones = 0
    }

    // 1. 対象 CLI エラー存在時の保存で 1 回発火、不在時と harnessDefaultAgent 変更時は非発火・非クリア。
    seedErrors([.claude: .httpError(statusCode: 500), .codex: .httpError(statusCode: 502)])
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .global)
    XCTAssertNil(coord.errorByKind[.claude], "カスタムコマンド保存で対象 CLI の操作エラーをクリア")
    XCTAssertEqual(coord.errorByKind[.codex], .httpError(statusCode: 502), "他 CLI に干渉しない")
    XCTAssertEqual(milestones, 1, "clearError はエラー存在時に 1 回だけ onMilestoneChange を発火")

    coord.clearError(for: .claude)
    XCTAssertEqual(milestones, 1, "clearError はエラー不在時に onMilestoneChange を発火しない")

    wc.applySetting(SettingChange(SettingKeys.harnessDefaultAgent, "codex"), scope: .global)
    XCTAssertEqual(coord.errorByKind[.codex], .httpError(statusCode: 502), "既定 CLI 変更では非クリア")
    XCTAssertEqual(milestones, 1, "既定 CLI 変更では onMilestoneChange 非発火")

    // 2. グローバル解除でもクリア＋1 回発火。
    seedErrors([.claude: .httpError(statusCode: 500)])
    wc.applySetting(SettingChange(SettingKeys.harnessAdapterCommandClaude, nil), scope: .global)
    XCTAssertNil(coord.errorByKind[.claude], "カスタムコマンド解除でも操作エラーをクリア")
    XCTAssertEqual(milestones, 1)

    // 3. 非アクティブ workspace 対象はアクティブ面の errorByKind を消さず、アクティブ WS 対象のみ消す。
    seedErrors([.claude: .httpError(statusCode: 503)])
    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[1])
    XCTAssertEqual(
      coord.errorByKind[.claude], .httpError(statusCode: 503),
      "非アクティブ workspace 対象の変更ではアクティブ面の操作エラーを消さない")
    XCTAssertEqual(milestones, 0)

    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand(cliStyle: "claude")),
      scope: .workspace, target: wc.workspaces[0])
    XCTAssertNil(coord.errorByKind[.claude], "アクティブ workspace 対象の保存で操作エラーをクリア")
    XCTAssertEqual(milestones, 1)
  }
}
