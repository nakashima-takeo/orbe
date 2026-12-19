import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 0 ターン目ドラフト待機（遅延接続・初回送信時接続）の `WindowController` 結線——初回入力なし起動のドラフト待機と
/// 未送信閉鎖の非永続、初回送信 → 接続中 → `.live`、接続中の中断と直後の再送信、同期診断による即時失敗と入力欄の保持、
/// 失敗バナーの閉じる操作、3 CLI 溝切替と `/model <id>`——を守る。
///
/// 壊れると何が起きるか。タブを開いただけで ACP プロセスが起動し、未送信のまま閉じたタブが会話 DB と閉じた会話一覧を
/// 汚す。初回送信の直後に何も表示されない、または中断・失敗で書いた依頼が消える。中断直後の再送信が衝突エラーになる。
/// 未導入 CLI への送信で偽の「接続中」が一瞬出る。CLI を切り替えても別 CLI のモデル ID が残る。
extension HarnessLaunchAndFirstInputTests {
  /// 初回入力なしの起動は ACP を起動せずドラフトで待機し、未送信のまま閉じても会話 DB と閉じた会話一覧に残らない。
  func testDraftLaunchStaysUnconnectedAndUnsentCloseLeavesNoTrace() throws {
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
    let stream = try XCTUnwrap(body.hostView.streamModel)
    nextTurn()
    XCTAssertEqual(stream.screenMode, .draft(banner: nil))
    XCTAssertEqual(body.draftConfig?.kind, .claude, "手動選択も優先順も無ければ導入済みの CLI を初期値にする")
    XCTAssertFalse(body.isConnecting)
    XCTAssertNil(body.projectedStatus, "ドラフトはタブの稼働状態を出さない")
    XCTAssertFalse(wc.hasAnyLiveHarnessEntries, "ACP プロセスを起動しない")
    XCTAssertTrue(stream.canCompose)

    stream.composer.updateDraftFromUser("送らずに閉じる依頼")
    let conversationId = body.conversationId.uuidString
    wc.closeTab(tab, origin: .gesture)
    nextTurn()
    let stored = try wc.harnessConversationStore.listConversations()
    XCTAssertFalse(stored.contains { $0.id == conversationId }, "未送信の会話を DB へ保存しない")
    XCTAssertThrowsError(try wc.harnessConversationStore.loadConversation(id: conversationId))
    XCTAssertFalse(
      wc.currentClosedAgentItems().contains { $0.anchorKey == "harness:\(conversationId)" },
      "未送信のタブは閉じた会話一覧（⌘⇧T）に出さない")
  }

  /// 初回送信は同じターンで接続中（バナーなしのストリーム・仮の発話カード・停止ボタン）へ移り、入力欄を消して
  /// ドラフト用のモデルポップオーバーを閉じる。接続完了で初回入力が送られて `.live` になる。
  func testFirstSubmitShowsConnectingStreamThenGoesLive() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)

    stream.openModelPalette()
    let palette = try XCTUnwrap(wc.model.harnessModelPalette, "ドラフトでもモデルポップオーバーを開ける")
    XCTAssertNotNil(palette.target.readState())

    stream.composer.updateDraftFromUser("!say first-draft-input")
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
    XCTAssertNil(body.pendingFirstInput)
    XCTAssertFalse(
      stream.displayedItems.contains { $0.id == HarnessStreamModel.freshPendingInputItemId },
      "本物の発話が届いたら仮の発話カードを外す")
  }

  /// 接続中の中断は入力欄へ初回入力を戻してドラフトへ戻り、ハブを同じターンで停止へ移すため、
  /// 直後の再送信が会話の二重オープンで失敗せず接続できる。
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
      wc.finalizeHarnessForTermination()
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

  /// 同期診断で利用できない CLI への送信は、接続中を経由せずに失敗バナーへ移り、入力欄を消さない。
  /// バナーの `×` でドラフトへ戻り、溝切替で未導入 CLI を選ぶと 1 行案内が出て、送信は同じ CLI の失敗になる。
  func testUnavailableCLISubmitFailsWithoutConnectingAndKeepsComposer() throws {
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])])
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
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

    stream.selectDraftCLI(.codex)
    XCTAssertEqual(body.draftConfig?.kind, .codex)
    XCTAssertEqual(
      stream.draftPresentation?.selectedAdapterProblem, .adapterNotInstalled(.codex),
      "未導入 CLI を選ぶと溝切替の下に 1 行案内を出す")
    stream.submitComposer()
    XCTAssertEqual(body.connectFailure, .adapterNotInstalled(.codex), "選択した CLI の失敗にする")
    XCTAssertEqual(stream.composer.draft, "未導入で送る依頼")

    stream.selectDraftCLI(.agy)
    XCTAssertNil(body.connectFailure, "別 CLI の選択は失敗を解除してドラフトへ戻す")
    XCTAssertEqual(stream.screenMode, .draft(banner: nil))
  }

  /// ドラフトの `/model <id>` は接続せず現在の CLI のモデルへ即時反映し、直近の手動選択として記録する。
  /// 溝切替は別 CLI のモデル ID を持ち越さず、戻った CLI では直近に手動選択したモデルを復元する。
  func testDraftGrooveSwitchAndSlashModelUpdateDraftWithoutConnecting() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    global[SettingKeys.harnessAdapterCommandCodex] =
      "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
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

    stream.selectDraftCLI(.claude)
    XCTAssertEqual(body.draftConfig?.model, "claude-sonnet-4-6", "同じ CLI の再選択はモデルを保つ")

    stream.selectDraftCLI(.codex)
    XCTAssertEqual(body.draftConfig?.kind, .codex)
    XCTAssertNil(body.draftConfig?.model, "別 CLI への切替で別 CLI のモデル ID を持ち越さない")
    XCTAssertEqual(wc.harnessConfigStore.snapshot().lastManualSelection()?.kind, .codex)

    stream.selectDraftCLI(.claude)
    XCTAssertEqual(body.draftConfig?.model, "claude-sonnet-4-6", "戻った CLI は直近の手動選択モデルを復元する")
    XCTAssertFalse(body.isConnecting)
  }

  /// 接続中に導入済み CLI が入れ替わっても、中断・非同期失敗でドラフトへ戻るとき選択中の CLI を保ち、
  /// 選択中の CLI が利用できなければ最新の診断を失敗バナーに出す。どちらも初回入力を入力欄へ戻す。
  func testFreshConnectExitKeepsSelectedCLIWhenAdaptersChangeWhileConnecting() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
    }
    let (body, stream) = try launchDraft(in: wc)
    let codexCommand = "'\(HarnessTestSupport.fakeACPPath)' --cli-style codex"
    let setInstalledCLI = { (claude: String?, codex: String?) in
      wc.applySetting(
        SettingChange(SettingKeys.harnessAdapterCommandClaude, claude), scope: .global)
      wc.applySetting(SettingChange(SettingKeys.harnessAdapterCommandCodex, codex), scope: .global)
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

  /// ACP の起動直後の終了（`.other`）は、CLI が変わらない限り失敗バナーを保ち、送った原文を入力欄へ戻す。
  func testAsyncOtherFailureKeepsBannerAndRestoresInput() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] =
      "\(fakeACPCommand()) --exit-code 1 --stderr boom"
    let wc = try restoreWorkspaces(
      [WorkspaceState(name: "main", rootPath: repo.root, activeTab: 0, tabs: [])], global: global)
    defer {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.finalizeHarnessForTermination()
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
    XCTAssertTrue(stream.canCompose, "失敗中も入力欄を編集・再送信できる")
  }

  // MARK: - Helpers

  func launchDraft(in wc: WindowController) throws -> (HarnessTabBody, HarnessStreamModel) {
    let opened = try XCTUnwrap(
      wc.launchHarnessTab(workspaceIndex: 0, cwd: repo.root, firstInput: nil))
    let body = try XCTUnwrap(wc.controlResolveTab(opened.tabId)?.harnessBody)
    let stream = try XCTUnwrap(body.hostView.streamModel)
    XCTAssertEqual(stream.screenMode, .draft(banner: nil), "前提: 0 ターン目ドラフト")
    return (body, stream)
  }
}
