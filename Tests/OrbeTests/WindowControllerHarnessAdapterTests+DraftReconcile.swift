import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHarnessAdapterTests {
  func testReconcileAutoReconnectsWhenComposerKeepsRecoveredInput() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchFailedFreshTab(in: wc, firstInput: "!say auto-retried")

    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()))
    XCTAssertEqual(
      wc.session.reconcileHarnessTabsAfterChange(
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

  func testFailureWithoutSelectedCLIRecoversWhenAnotherCLIBecomesAvailable() throws {
    try breakManagedCodexAdapter()
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    func launch(
      _ input: String, _ selection: SessionController.NewTabSelection
    ) throws -> HarnessTabBody {
      let opened = try XCTUnwrap(
        wc.session.launchHarnessTab(
          workspaceIndex: 0, cwd: repo.root, firstInput: input, selection: selection))
      let body = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId)?.harnessBody)
      waitForAdapterSetupRequired(body: body, kind: .codex, "前提: codex の設定エラーで失敗する")
      XCTAssertNil(body.draftConfig?.kind, "前提: CLI を選んでいない")
      return body
    }
    let background = try launch("!say background", .unselected)
    let front = try launch("!say resent", .tab)

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()), scope: .global)
    XCTAssertFalse(background.isConnecting)
    XCTAssertNil(background.connectFailure)
    XCTAssertEqual(wc.harnessHost(of: background)?.streamModel?.composer.draft, "!say background")
    pumpMain(
      until: {
        guard case .live(let hub) = front.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      }, "使えるようになった claude で送り直す")
    guard case .live(let hub) = front.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("resent"))
  }

  func testAdapterOnlyAllCandidatesUnavailableAutoReconnectsAfterCommandChange() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    try wc.harnessConfigStore.setGlobalFallbackPriority(
      [HarnessFallbackCandidate(kind: .claude, model: "fake-small")])
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: "!say fallback-retried", selection: .tab))
    let body = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId)?.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    guard case .allFallbackCandidatesUnavailable(_, true)? = body.connectFailure else {
      return XCTFail("前提: アダプタ起因だけの全候補不可: \(String(describing: body.connectFailure))")
    }
    XCTAssertEqual(stream.composer.draft, "!say fallback-retried")

    wc.session.applySetting(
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

  func testReconcileReturnsEditedAndBackgroundFailuresToDraftWithoutSending() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (activeBody, activeStream) = try launchFailedFreshTab(in: wc, firstInput: "!say original")
    let (backgroundBody, backgroundStream) = try launchFailedFreshTab(
      in: wc, firstInput: "!say background", selection: .unselected)
    activeStream.composer.updateDraftFromUser("!say edited")

    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()))
    XCTAssertEqual(
      wc.session.reconcileHarnessTabsAfterChange(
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

  func testReconcileFallbackSettingsChangeDoesNotReinspectAdapters() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil))
    let tab = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId))
    let body = try XCTUnwrap(tab.harnessBody)
    let before = try XCTUnwrap(body.draftEnvironment?.adapterStatuses)

    let adaptersDir = try harnessAdaptersFolder()
    try AdapterSupport.seedManagedBinary(in: adaptersDir, seed: .init(kind: .codex))
    let codexGen = try AdapterSupport.currentGenerationDir(for: .codex, in: adaptersDir)
    try Data("{corrupt".utf8).write(to: codexGen.appendingPathComponent("manifest.json"))
    XCTAssertNotEqual(
      wc.session.inspectHarnessWorkspace(wc.current).environment.adapterStatuses,
      before, "前提: 診断を取り直せば管理導入先の破損が見える")

    wc.settingsStore.applyGlobal(
      SettingChange(SettingKeys.harnessFallbackThreshold, .percent90))
    XCTAssertEqual(
      wc.session.reconcileHarnessTabsAfterChange(
        .fallbackSettingsChanged(.harnessFallbackThreshold)), [])
    XCTAssertEqual(body.draftEnvironment?.adapterStatuses, before, "アダプタ診断は取り直さない")
    XCTAssertFalse(body.isConnecting)
  }

  private func launchFailedFreshTab(
    in wc: WindowController,
    firstInput: String,
    selection: SessionController.NewTabSelection = .tab
  ) throws -> (HarnessTabBody, HarnessStreamModel) {
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(
        workspaceIndex: 0, cwd: repo.root, firstInput: firstInput, selection: selection))
    let body = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId)?.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(nil), "前提: 全 CLI 未導入で失敗")
    XCTAssertEqual(stream.composer.draft, firstInput, "前提: 入力欄へ原文を戻している")
    return (body, stream)
  }
}
