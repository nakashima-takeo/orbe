import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessLaunchAndFirstInputTests {
  func testDraftLaunchStaysUnconnectedAndUnsentCloseLeavesNoTrace() throws {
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
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    nextTurn()
    XCTAssertEqual(stream.screenMode, .draft(banner: nil))
    XCTAssertEqual(body.draftConfig?.kind, .claude, "手動選択も優先順も無ければ導入済みの CLI を初期値にする")
    XCTAssertFalse(body.isConnecting)
    XCTAssertNil(body.projectedStatus, "ドラフトはタブの稼働状態を出さない")
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries, "ACP プロセスを起動しない")
    XCTAssertTrue(stream.canCompose)

    stream.composer.updateDraftFromUser("送らずに閉じる依頼")
    let conversationId = body.conversationId.uuidString
    wc.closeTab(tab)
    nextTurn()
    let stored = try wc.harnessConversationStore.listConversations()
    XCTAssertFalse(stored.contains { $0.id == conversationId }, "未送信の会話を DB へ保存しない")
    XCTAssertThrowsError(try wc.harnessConversationStore.loadConversation(id: conversationId))
    XCTAssertFalse(
      wc.currentClosedAgentItems().contains { $0.anchorKey == "harness:\(conversationId)" },
      "未送信のタブは閉じた会話一覧（⌘⇧T）に出さない")
  }

  func testFirstSubmitShowsConnectingStreamThenGoesLive() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)

    stream.openModelPalette()
    let palette = try XCTUnwrap(wc.model.harnessModelPalette, "ドラフトでもモデルポップオーバーを開ける")
    XCTAssertNotNil(palette.target.readState())

    stream.composer.updateDraftFromUser("!say first-draft-input")
    let store = wc.harnessConversationStore
    let database = try store.requireDatabase()
    let scope = HarnessConversationScope.conversation(body.conversationId)
    store.flushPendingComposerDrafts()
    XCTAssertEqual(try database.loadComposerDraft(scope: scope), "!say first-draft-input")
    stream.submitComposer()
    XCTAssertTrue(body.isConnecting)
    XCTAssertEqual(stream.composer.draft, "", "接続を開始できたので入力欄を消す")
    XCTAssertEqual(stream.screenMode, .stream(banner: nil))
    XCTAssertTrue(stream.isFreshConnecting)
    XCTAssertFalse(stream.canCompose)
    XCTAssertTrue(stream.canStop, "接続中は停止ボタンを出す")
    XCTAssertEqual(stream.displayedItems.last?.id, HarnessStreamModel.freshPendingInputItemId)
    XCTAssertNil(palette.target.readState(), "接続開始でドラフト用の接続口は対象を失う")
    XCTAssertNil(wc.model.harnessModelPalette, "接続開始で開いていたポップオーバーを閉じる")

    pumpMain(
      until: {
        guard case .live(let hub) = body.binding else { return false }
        return Support.outcomeCount(in: hub) >= 1
      },
      "接続完了で初回入力が送られる")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    XCTAssertTrue(Support.messages(in: hub, sessionId: "s1").contains("first-draft-input"))
    XCTAssertNil(try database.loadComposerDraft(scope: scope))
    XCTAssertNil(body.pendingFirstInput)
    XCTAssertFalse(
      stream.displayedItems.contains { $0.id == HarnessStreamModel.freshPendingInputItemId },
      "本物の発話が届いたら仮の発話カードを外す")
  }

  func testCancelDuringFreshConnectRestoresInputAndImmediateResubmitConnects() throws {
    let dir = TestScratch.caseDir
    let holdInit = dir.appendingPathComponent("cancel-hold").path
    let allowExit = dir.appendingPathComponent("cancel-allow").path
    let pidPath = dir.appendingPathComponent("cancel.pid").path
    FileManager.default.createFile(atPath: allowExit, contents: Data())
    defer { FileManager.default.createFile(atPath: holdInit, contents: Data()) }
    let script = try HarnessEngineTests.makeTimedGatedACPScript(
      named: "cancel_fresh_connect.py",
      termFlag: dir.appendingPathComponent("cancel-term").path,
      allowExit: allowExit, pidFile: pidPath, holdInitializeUntil: holdInit)
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = "'\(script)'"
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)

    stream.composer.updateDraftFromUser("/review 中断する依頼")
    stream.submitComposer()
    _ = try HarnessTestSupport.waitForPid(atPath: pidPath)
    XCTAssertTrue(body.isConnecting, "前提: ACP のハンドシェイク待ち")

    stream.interruptConversation()
    XCTAssertFalse(body.isConnecting)
    XCTAssertEqual(stream.screenMode, .draft(banner: nil), "中断でドラフトへ戻る")
    XCTAssertEqual(stream.composer.draft, "/review 中断する依頼", "中断した初回入力を入力欄へ戻す")
    XCTAssertNil(body.pendingFirstInput)
    XCTAssertNil(body.connectFailure)

    stream.composer.updateDraftFromUser("!say resubmitted")
    stream.submitComposer()
    XCTAssertTrue(body.isConnecting, "中断直後の再送信で接続を開始する")
    FileManager.default.createFile(atPath: holdInit, contents: Data())
    pumpMain(
      until: {
        if case .live = body.binding { return true }
        return body.connectFailure != nil
      },
      "再送信の接続が確定する")
    XCTAssertNil(body.connectFailure, "停止中の旧接続と衝突しない")
    guard case .live(let hub) = body.binding else { return XCTFail(".live でない") }
    pumpMain(
      until: {
        Support.deliveredItems(in: hub, sessionId: "s1").flatMap { $0 }.contains {
          $0.shown.contains("resubmitted")
        }
      },
      "再送信した初回入力が親へ配信される")
  }

  func testUnavailableCLISubmitFailsWithoutConnectingAndKeepsComposer() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    XCTAssertNil(body.draftConfig?.kind, "全 CLI 未導入かつ手動選択なしなら CLI は未解決")
    XCTAssertEqual(stream.draftPresentation?.selectedAdapterProblem, .noAdapterInstalled)

    stream.composer.updateDraftFromUser("未導入で送る依頼")
    let serial = stream.composer.programmaticTextSerial
    stream.submitComposer()
    XCTAssertFalse(body.isConnecting)
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries, "ACP プロセスを起動しない")
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(nil))
    XCTAssertTrue(stream.isFreshFailure)
    guard case .stream(let banner?) = stream.screenMode else { return XCTFail("失敗バナーを出す") }
    XCTAssertEqual(banner.dismissAction, .returnToDraft)
    XCTAssertEqual(banner.secondaryActions, [.retryFreshSubmit])
    XCTAssertEqual(stream.composer.draft, "未導入で送る依頼")
    XCTAssertEqual(stream.composer.programmaticTextSerial, serial, "入力欄へ再代入せず取り消し履歴を保つ")

    stream.returnToDraft()
    XCTAssertEqual(stream.screenMode, .draft(banner: nil), "バナーの × でドラフトへ戻る")
    XCTAssertNil(body.connectFailure)
    XCTAssertEqual(stream.composer.draft, "未導入で送る依頼", "ドラフト復帰でも入力欄を保つ")

    stream.actions.onSetDraftModel(nil, .codex)
    XCTAssertEqual(body.draftConfig?.kind, .codex)
    XCTAssertEqual(
      stream.draftPresentation?.selectedAdapterProblem, .adapterNotInstalled(.codex),
      "未導入 CLI を選ぶとフッター帯の下に 1 行案内を出す")
    stream.submitComposer()
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(.codex), "選択した CLI の失敗にする")
    XCTAssertEqual(stream.composer.draft, "未導入で送る依頼")

    stream.actions.onSetDraftModel(nil, .agy)
    XCTAssertNil(body.connectFailure, "別 CLI の選択は失敗を解除してドラフトへ戻す")
    XCTAssertEqual(stream.screenMode, .draft(banner: nil))
  }

  func testDraftModelSelectionAndSlashModelUpdateDraftWithoutConnecting() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)

    stream.composer.updateDraftFromUser("/model claude-sonnet-4-6")
    stream.submitComposer()
    XCTAssertEqual(stream.composer.draft, "")
    XCTAssertFalse(body.isConnecting, "`/model <id>` は接続しない")
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries)
    XCTAssertEqual(body.draftConfig?.model, "claude-sonnet-4-6")
    XCTAssertEqual(stream.draftPresentation?.model, "claude-sonnet-4-6")
    let recorded = wc.harnessConfigStore.snapshot()
    XCTAssertEqual(recorded.lastManualSelection()?.kind, .claude)
    XCTAssertEqual(recorded.lastManualModel(for: .claude), "claude-sonnet-4-6")

    stream.actions.onSetDraftModel("gpt-5.4", .codex)
    XCTAssertEqual(body.draftConfig?.kind, .codex)
    XCTAssertEqual(body.draftConfig?.model, "gpt-5.4")
    XCTAssertEqual(wc.harnessConfigStore.snapshot().lastManualSelection()?.kind, .codex)
    XCTAssertEqual(
      wc.harnessConfigStore.snapshot().lastManualModel(for: .claude), "claude-sonnet-4-6",
      "別 CLI へ切り替えても前 CLI の手動選択モデル記憶を保つ")
    XCTAssertFalse(body.isConnecting)
  }

  func testDraftOffersTheListItsCLILastSentInTheSameFolderWithoutConnecting() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] =
      fakeACPCommand() + #" --commands-json '[{"name":"deploy","description":""}]'"#
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (_, connected) = try launchDraft(in: wc)
    connected.composer.updateDraftFromUser("!say 接続")
    connected.submitComposer()
    pumpMain(until: { connected.liveHub != nil }, timeout: Support.timeout, "1 つ目の会話の接続が完了する")

    let window = try XCTUnwrap(wc.window as? OrbeWindowFake)
    window.isKey = true
    let (body, stream) = try launchDraft(in: wc)
    pumpMain(
      until: {
        window.contentView?.layoutSubtreeIfNeeded()
        return stream.focusCoordinator.activeFocus == .composer
      },
      timeout: Support.timeout, "2 つ目の会話の入力欄へフォーカスが移る")
    let offered = {
      stream.composer.slashCandidates.filter { $0.kind == .cliCommand(.claude) }.map(\.name)
    }
    stream.composer.updateDraftFromUser("/")
    pumpMain(until: { !offered().isEmpty }, timeout: Support.timeout, "保存した一覧が候補に出る")
    XCTAssertEqual(offered(), ["deploy"])

    stream.actions.onSetDraftModel(nil, .codex)
    XCTAssertEqual(stream.composer.slashCandidates.map(\.name), ["model"], "ほかの CLI の一覧は出さない")
    stream.actions.onSetDraftModel(nil, .claude)
    XCTAssertEqual(offered(), ["deploy"])
    XCTAssertFalse(body.isConnecting)
    XCTAssertNil(stream.liveHub)
  }

  func testFreshConnectExitKeepsSelectedCLIWhenAdaptersChangeWhileConnecting() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    let codexCommand = "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    let setInstalledCLI = { (claude: String?, codex: String?) in
      wc.session.applySetting(
        SettingChange(SettingKeys.harnessAdapterCommandClaude, claude), scope: .global)
      wc.session.applySetting(
        SettingChange(SettingKeys.harnessAdapterCommandCodex, codex), scope: .global)
    }

    stream.composer.updateDraftFromUser("!say cancelled")
    stream.submitComposer()
    XCTAssertTrue(body.isConnecting, "前提: claude で接続中")
    setInstalledCLI(nil, codexCommand)
    stream.interruptConversation()
    XCTAssertEqual(body.draftConfig?.kind, .claude, "中断は選択中の CLI を保つ")
    XCTAssertNil(body.connectFailure)
    XCTAssertEqual(stream.composer.draft, "!say cancelled")

    setInstalledCLI(fakeACPCommand(), nil)
    stream.composer.updateDraftFromUser("!say failed")
    stream.submitComposer()
    XCTAssertTrue(body.isConnecting, "前提: claude で接続中")
    setInstalledCLI(nil, codexCommand)
    pumpMain(until: { !body.isConnecting }, "claude を起動できず接続が終わる")
    XCTAssertEqual(body.draftConfig?.kind, .claude, "非同期失敗も選択中の CLI を保つ")
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(.claude), "選択中の CLI の最新の診断を出す")
    XCTAssertTrue(stream.isFreshFailure)
    XCTAssertEqual(stream.composer.draft, "!say failed")
  }

  func testAsyncOtherFailureKeepsBannerAndRestoresInput() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] =
      "\(fakeACPCommand()) --exit-code 1 --stderr boom"
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)

    stream.composer.updateDraftFromUser("!say crashed")
    stream.submitComposer()
    XCTAssertTrue(body.isConnecting, "前提: 診断は通り、非同期接続へ進む")
    pumpMain(until: { !body.isConnecting }, "ACP が起動直後に終了して接続が終わる")
    guard case .other = body.connectFailure else {
      return XCTFail("`.other` の失敗を保つ: \(String(describing: body.connectFailure))")
    }
    XCTAssertEqual(body.draftConfig?.kind, .claude, "CLI は変わらない")
    XCTAssertTrue(stream.isFreshFailure, "失敗バナーを出す")
    XCTAssertEqual(stream.composer.draft, "!say crashed", "送った原文を入力欄へ戻す")
    let store = wc.harnessConversationStore
    store.flushPendingComposerDrafts()
    let scope = HarnessConversationScope.conversation(body.conversationId)
    XCTAssertEqual(try store.requireDatabase().loadComposerDraft(scope: scope), "!say crashed")
    XCTAssertTrue(stream.canCompose, "失敗中も入力欄を編集・再送信できる")
  }

  func launchDraft(in wc: WindowController) throws -> (HarnessTabBody, HarnessStreamModel) {
    let opened = try XCTUnwrap(
      wc.session.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil))
    let body = try XCTUnwrap(wc.session.controlResolveTab(opened.tabId)?.harnessBody)
    let stream = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel)
    XCTAssertEqual(stream.screenMode, .draft(banner: nil), "前提: 0 ターン目ドラフト")
    return (body, stream)
  }
}
