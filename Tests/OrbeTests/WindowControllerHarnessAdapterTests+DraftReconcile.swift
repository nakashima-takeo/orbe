import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定・アダプタ変更の単一調停口 `reconcileHarnessTabsAfterChange` の 0 ターン目ドラフト契約——入力欄が復元した
/// 原文のままのときだけ自動再接続して送信し、書き換え済みなら送らずドラフトへ戻すこと、候補外の背景タブは失敗の
/// 原因が解消したらドラフトへ戻すこと、切替条件だけの変更は診断を取り直さないこと——を守る。
///
/// 壊れると何が起きるか。アダプタ導入後に書き換え途中の入力が勝手に送られる、または自動再接続しても入力欄に
/// 送った文が残って二重送信を招く。原因が解消した背景タブに失敗バナーが残り続ける。切替条件の変更のたびに
/// アダプタ診断のファイル I/O が走る。
extension WindowControllerHarnessAdapterTests {
  /// 復元した原文のままの失敗タブは、アダプタが利用可能になった調停 1 回で再接続し、その原文を送る。
  func testReconcileAutoReconnectsWhenComposerKeepsRecoveredInput() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchFailedFreshTab(in: wc, firstInput: "!say auto-retried")

    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()))
    XCTAssertEqual(
      wc.reconcileHarnessTabsAfterChange(
        .adapterCommandChanged(kind: .claude, scope: .global, workspaceId: wc.current.id)),
      [.claude], "自動再接続を始めた CLI を返す")
    XCTAssertTrue(body.isConnecting)
    XCTAssertEqual(stream.composer.draft, "", "送り直した原文は入力欄から消す")
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "自動再接続で原文が送られる")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("auto-retried"))
  }

  /// CLI を選ばずに送って失敗したタブは、失敗の表示が指す CLI（設定に問題がある codex）とは別の CLI が使えるように
  /// なっても復帰する。前面のタブは原文を送り直し、背景のタブは送らずにドラフトへ戻る。
  func testFailureWithoutSelectedCLIRecoversWhenAnotherCLIBecomesAvailable() throws {
    try breakManagedCodexAdapter()
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let launch = { (input: String, selects: Bool) throws -> HarnessTabBody in
      let opened = try XCTUnwrap(
        wc.launchHarnessTab(
          workspaceIndex: 0, cwd: self.repo.root, firstInput: input, selects: selects))
      let body = try XCTUnwrap(wc.controlResolveTab(opened.tabId)?.harnessBody)
      self.waitForAdapterSetupRequired(body: body, kind: .codex, "前提: codex の設定エラーで失敗する")
      XCTAssertNil(body.draftConfig?.kind, "前提: CLI を選んでいない")
      return body
    }
    let background = try launch("!say background", false)
    let front = try launch("!say resent", true)

    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()), scope: .global)
    XCTAssertFalse(background.isConnecting)
    XCTAssertNil(background.connectFailure)
    XCTAssertEqual(background.hostView.streamModel?.composer.draft, "!say background")
    pumpMain(
      until: {
        guard case .live(let hub) = front.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      }, "使えるようになった claude で送り直す")
    guard case .live(let hub) = front.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("resent"))
  }

  /// 全候補がアダプタ起因だけで使えずに止まったタブは、アダプタのコマンド変更（判定材料の変更通知を伴う本番の経路）で
  /// 起動できるようになると、通知で失敗表示が先に外れることなく原文のまま自動再接続して送る。
  func testAdapterOnlyAllCandidatesUnavailableAutoReconnectsAfterCommandChange() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    try wc.harnessConfigStore.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "fake-small")], scope: .global)
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say fallback-retried", selects: true))
    let body = try XCTUnwrap(wc.controlResolveTab(opened.tabId)?.harnessBody)
    let stream = try XCTUnwrap(body.hostView.streamModel)
    guard case .allFallbackCandidatesUnavailable(_, true)? = body.connectFailure else {
      return XCTFail("前提: アダプタ起因だけの全候補不可: \(String(describing: body.connectFailure))")
    }
    XCTAssertEqual(stream.composer.draft, "!say fallback-retried")

    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()), scope: .global)
    XCTAssertTrue(body.isConnecting, "アダプタの設定で起動できるようになったら自動再接続する")
    XCTAssertEqual(stream.composer.draft, "", "送り直した原文は入力欄から消す")
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "自動再接続で原文が送られる")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertEqual(hub.rootSession.currentModel, "fake-small", "優先順の候補で起動する")
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("fallback-retried"))
  }

  /// 書き換えた失敗タブは送らずにドラフトへ戻し（再接続を始めた CLI は無い）、自動再接続の候補外の背景タブも失敗の原因が
  /// 解消したらドラフトへ戻す。どちらも入力欄の内容を保ち、接続しない。
  func testReconcileReturnsEditedAndBackgroundFailuresToDraftWithoutSending() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let (activeBody, activeStream) = try launchFailedFreshTab(in: wc, firstInput: "!say original")
    let (backgroundBody, backgroundStream) = try launchFailedFreshTab(
      in: wc, firstInput: "!say background", selects: false)
    activeStream.composer.updateDraftFromUser("!say edited")

    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()))
    XCTAssertEqual(
      wc.reconcileHarnessTabsAfterChange(
        .adapterCommandChanged(kind: .claude, scope: .global, workspaceId: wc.current.id)),
      [], "書き換え済みの入力は送らない")

    for (body, stream, text) in [
      (activeBody, activeStream, "!say edited"),
      (backgroundBody, backgroundStream, "!say background"),
    ] {
      XCTAssertFalse(body.isConnecting, "\(text): 接続しない")
      XCTAssertNil(body.connectFailure, "\(text): 原因が解消した失敗を解除する")
      XCTAssertEqual(stream.screenMode, .draft(banner: nil))
      XCTAssertEqual(body.draftConfig?.kind, .claude, "\(text): 未明示の CLI を利用可能な CLI へ追従させる")
      XCTAssertEqual(stream.composer.draft, text, "\(text): 入力欄の内容を保つ")
    }
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries)
  }

  /// 切替条件だけの変更はアダプタ診断を取り直さず、自動再接続もしない（管理導入先を壊しても、ドラフトの診断は変更前のまま）。
  func testReconcileFallbackSettingsChangeDoesNotReinspectAdapters() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil))
    let tab = try XCTUnwrap(wc.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    let before = try XCTUnwrap(body.draftEnvironment?.adapterStatuses)

    let adaptersDir = try harnessAdaptersFolder()
    try AdapterSupport.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex))
    let codexGen = try AdapterSupport.currentGenerationDir(for: .codex, in: adaptersDir)
    try Data("{corrupt".utf8).write(to: codexGen.appendingPathComponent("manifest.json"))
    XCTAssertNotEqual(
      wc.inspectHarnessWorkspace(wc.current).environment.adapterStatuses,
      before, "前提: 診断を取り直せば管理導入先の破損が見える")

    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessFallbackThreshold, .percent90))
    XCTAssertEqual(
      wc.reconcileHarnessTabsAfterChange(
        .fallbackSettingsChanged(
          .harnessFallbackThreshold, scope: .global, workspaceId: wc.current.id)), [])
    XCTAssertEqual(body.draftEnvironment?.adapterStatuses, before, "アダプタ診断は取り直さない")
    XCTAssertFalse(body.isConnecting)
  }

  /// 全 CLI 未導入で初回入力付き起動し、同期診断で失敗したタブ（入力欄へ原文を戻した状態）。
  private func launchFailedFreshTab(
    in wc: WindowController,
    firstInput: String,
    selects: Bool = true
  ) throws -> (HarnessTabBody, HarnessStreamModel) {
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: firstInput, selects: selects))
    let body = try XCTUnwrap(wc.controlResolveTab(opened.tabId)?.harnessBody)
    let stream = try XCTUnwrap(body.hostView.streamModel)
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(nil), "前提: 全 CLI 未導入で失敗")
    XCTAssertEqual(stream.composer.draft, firstInput, "前提: 入力欄へ原文を戻している")
    return (body, stream)
  }
}
