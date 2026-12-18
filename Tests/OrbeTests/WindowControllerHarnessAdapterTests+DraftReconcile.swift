import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 設定・アダプタ変更の単一調停口 `reconcileHarnessTabsAfterChange` の 0 ターン目ドラフト契約——入力欄が復元した
/// 原文のままのときだけ自動再接続して送信し、書き換え済みなら送らずドラフトへ戻すこと、候補外の背景タブは失敗の
/// 原因が解消したらドラフトへ戻すこと、既定モデルだけの変更は診断を取り直さずにドラフトへ反映すること——を守る。
///
/// 壊れると何が起きるか。アダプタ導入後に書き換え途中の入力が勝手に送られる、または自動再接続しても入力欄に
/// 送った文が残って二重送信を招く。原因が解消した背景タブに失敗バナーが残り続ける。既定モデルの変更がドラフトの
/// 表示へ反映されない。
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
    XCTAssertTrue(
      wc.reconcileHarnessTabsAfterChange(
        .adapterCommandChanged(kind: .claude, scope: .global, workspaceId: wc.current.id)),
      "自動再接続を開始したら true を返す")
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

  /// 書き換えた失敗タブは送らずにドラフトへ戻し（`false` を返す）、自動再接続の候補外の背景タブも失敗の原因が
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
    XCTAssertFalse(
      wc.reconcileHarnessTabsAfterChange(
        .adapterCommandChanged(kind: .claude, scope: .global, workspaceId: wc.current.id)),
      "書き換え済みの入力は送らない")

    for (body, stream, text) in [
      (activeBody, activeStream, "!say edited"),
      (backgroundBody, backgroundStream, "!say background"),
    ] {
      XCTAssertFalse(body.isConnecting, "\(text): 接続しない")
      XCTAssertNil(body.connectFailure, "\(text): 原因が解消した失敗を解除する")
      XCTAssertEqual(stream.screenMode, .draft)
      XCTAssertEqual(body.draftConfig?.kind, .claude, "\(text): 未明示の CLI を利用可能な CLI へ追従させる")
      XCTAssertEqual(stream.composer.draft, text, "\(text): 入力欄の内容を保つ")
    }
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries)
  }

  /// 既定モデルだけの変更は、ドラフトの既定モデル表示へ反映し、自動再接続はしない。
  func testReconcileDefaultModelChangeUpdatesDraftWithoutReconnecting() throws {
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
    let body = try XCTUnwrap(wc.controlResolveTab(opened.tabId)?.harnessBody)
    let stream = try XCTUnwrap(body.hostView.streamModel)
    XCTAssertNil(stream.draftPresentation?.effectiveModel, "前提: 既定モデル未設定")

    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessDefaultModelClaude, "claude-sonnet-4-6"))
    XCTAssertFalse(
      wc.reconcileHarnessTabsAfterChange(
        .defaultModelChanged(kind: .claude, scope: .global, workspaceId: wc.current.id)))
    XCTAssertEqual(stream.draftPresentation?.effectiveModel, "claude-sonnet-4-6")
    XCTAssertEqual(stream.draftPresentation?.modelIsExplicit, false, "既定モデルは明示指定として扱わない")
    XCTAssertFalse(body.isConnecting)
  }

  /// 既定モデルだけの変更はアダプタ診断を取り直さない（管理導入先を壊しても、ドラフトの診断は変更前のまま）。
  func testReconcileDefaultModelChangeDoesNotReinspectAdapters() throws {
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
      wc.inspectHarnessWorkspace(settings: wc.harnessTabSettings(for: tab)).environment
        .adapterStatuses,
      before, "前提: 診断を取り直せば管理導入先の破損が見える")

    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessDefaultModelClaude, "claude-sonnet-4-6"))
    wc.reconcileHarnessTabsAfterChange(
      .defaultModelChanged(kind: .claude, scope: .global, workspaceId: wc.current.id))
    XCTAssertEqual(body.draftEnvironment?.defaultModels[.claude], "claude-sonnet-4-6")
    XCTAssertEqual(body.draftEnvironment?.adapterStatuses, before, "アダプタ診断は取り直さない")
  }

  /// 未明示の CLI が別の未導入 CLI へ変わる調停は、失敗と入力欄の原文を保ったまま理由だけをその CLI の診断へ
  /// 差し替え、その CLI を導入した調停で原文を自動再接続する。
  func testReconcileSwapsDiagnosisAndKeepsAutoRetryWhenImplicitCLIStaysUnavailable() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchFailedFreshTab(in: wc, firstInput: "!say swapped")

    wc.applySetting(SettingChange(SettingKeys.harnessDefaultAgent, "codex"), scope: .global)
    XCTAssertEqual(body.draftConfig?.kind, .codex, "未明示の CLI は既定 CLI の変更へ追従する")
    XCTAssertEqual(
      body.connectFailure, .adapterNotInstalled(.codex), "失敗を保ち、理由を codex の診断へ差し替える")
    XCTAssertFalse(body.isConnecting)
    XCTAssertEqual(stream.composer.draft, "!say swapped", "入力欄の原文を保つ")

    wc.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandCodex, fakeACPCommand(cliStyle: "codex")),
      scope: .global)
    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "codex の導入で原文を自動再接続して送る")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("swapped"))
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
