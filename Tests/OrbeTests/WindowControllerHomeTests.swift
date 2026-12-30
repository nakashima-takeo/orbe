import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

@MainActor
final class WindowControllerHomeTests: OrbeTestCase {
  typealias Support = HarnessEngineTestSupport

  private var wc: WindowController!

  override func setUpWithError() throws {
    try super.setUpWithError()
    AppStatePersistence.save(
      AppStateFile(cachedShellPath: "/usr/bin:/bin", preferredLanguage: "ja"))
    try Support.stageBundledOrbeMcp()
  }

  override func tearDown() {
    if let wc {
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
    wc = nil
    super.tearDown()
  }

  private func fakeACPCommand(cliStyle: String = "claude") -> String {
    "'\(HarnessTestSupport.fakeACPPath)' --cli-style \(cliStyle)"
  }

  private func launch(global: SettingsLayer = SettingsLayer()) throws {
    SettingsPersistence.saveGlobal(global)
    let file = WorkspacesFile(
      version: WorkspacePersistence.version, activeWorkspace: 0,
      workspaces: [
        WorkspaceState(name: "main", rootPath: TestScratch.caseDir.path, activeTab: 0, tabs: [])
      ])
    try JSONEncoder().encode(file).write(to: workspacesFile())
    wc = WindowController(window: OrbeWindowFake())
  }

  private func showHome() throws -> (body: HarnessTabBody, stream: HarnessStreamModel) {
    wc.session.switchWorkspace(to: try XCTUnwrap(wc.store.homeIndex))
    let body = try XCTUnwrap(wc.activeTab?.harnessBody)
    return (body, try XCTUnwrap(wc.harnessHost(of: body)?.streamModel))
  }

  private func listedHomeTabs() throws -> (ids: [Int], active: [Int]) {
    let home = try XCTUnwrap(wc.store.home).workspaceId
    let tabs = try wc.session.controlListTabs(workspaceId: home).get()
    return (
      tabs.compactMap { $0["tabId"] as? Int },
      tabs.filter { $0["active"] as? Bool == true }.compactMap { $0["tabId"] as? Int }
    )
  }

  func testHomeRestoresDraftsAfterRestartWithoutOpeningHome() throws {
    try launch()
    let first = try showHome()
    let firstItem = try XCTUnwrap(first.body.stash.add("初稿"))
    let discarded = try XCTUnwrap(first.body.stash.add("削除対象"))
    first.body.stash.add("次の依頼")
    first.body.stash.update(seq: firstItem.seq, text: "改稿")
    first.body.stash.remove(seq: discarded.seq)
    first.stream.composer.updateDraftFromUser("  一行目\0\n二行目  ")
    wc.session.switchWorkspace(to: 0)
    wc.session.finalizeHarnessForTermination()
    wc.session.flushSave()

    wc = WindowController(window: OrbeWindowFake())
    XCTAssertTrue(try XCTUnwrap(wc.store.home?.tab.harnessBody).isDormant)
    wc.session.finalizeHarnessForTermination()
    wc.session.flushSave()

    wc = WindowController(window: OrbeWindowFake())
    let restored = try showHome()
    XCTAssertEqual(restored.body.stash.items.map(\.text), ["次の依頼", "改稿"])
    XCTAssertEqual(restored.stream.composer.draft, "  一行目\n二行目  ")
  }

  func testHomeOpensEmptyAndEditableWhenTheDraftIsCorrupt() throws {
    try launch()
    let store = wc.harnessConversationStore
    store.saveStash([.init(seq: 1, text: "控え")], scope: .home)
    try store.requireDatabase().db.exec("INSERT INTO home_composer_draft VALUES (1, X'41')")

    let home = try showHome()

    XCTAssertFalse(store.isAvailable)
    XCTAssertTrue(home.stream.canCompose)
    XCTAssertEqual(home.body.stash.items, [])
    XCTAssertEqual(home.stream.composer.draft, "")
  }

  func testUnreadHomeDraftSurvivesEditingStashingAndSendingUntilTheNextHome() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    try launch(global: global)
    let store = wc.harnessConversationStore
    let database = try store.requireDatabase()
    let saved = HarnessStashItem(seq: 5, text: "既存の控え")
    store.saveStash([saved], scope: .home)
    try database.upsertComposerDraft("復元対象", scope: .home)
    try database.db.exec("ALTER TABLE home_composer_draft RENAME TO unreadable")
    let home = try showHome()
    XCTAssertEqual(home.body.stash.items, [saved])
    XCTAssertTrue(home.stream.composer.draft.isEmpty)
    XCTAssertTrue(home.stream.canCompose)

    try database.db.exec("ALTER TABLE unreadable RENAME TO home_composer_draft")
    home.stream.composer.updateDraftFromUser("追加分")
    store.flushPendingComposerDrafts()
    home.stream.stashComposer()
    XCTAssertTrue(home.stream.composer.draft.isEmpty)
    XCTAssertEqual(try database.loadComposerDraft(scope: .home), "復元対象")
    home.stream.composer.updateDraftFromUser("!say send")
    home.stream.submitComposer()
    XCTAssertTrue(home.body.isConnecting)
    store.flushPendingComposerDrafts()

    XCTAssertEqual(try database.loadComposerDraft(scope: .home), "復元対象")
    XCTAssertEqual(try database.loadStash(scope: .home).map(\.text), ["追加分", "既存の控え"])
    wc.statusModel.onSelectHome()
    let next = try showHome()
    XCTAssertEqual(next.stream.composer.draft, "復元対象")
    XCTAssertEqual(next.body.stash.items, [.init(seq: 6, text: "追加分"), saved])
  }

  func testSendingFromStashWithAnUnreadHomeDraftMovesOnlyTheTextWrittenSince() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    let cases: [(stashesFirst: Bool, moved: String?)] = [(false, "書きかけ"), (true, nil)]
    for (stashesFirst, moved) in cases {
      try launch(global: global)
      let store = wc.harnessConversationStore
      let database = try store.requireDatabase()
      try database.upsertComposerDraft("復元対象", scope: .home)
      try database.db.exec("ALTER TABLE home_composer_draft RENAME TO unreadable")
      let home = try showHome()
      try database.db.exec("ALTER TABLE unreadable RENAME TO home_composer_draft")
      let sending = try XCTUnwrap(home.body.stash.add("!say from-stash"))
      home.stream.composer.updateDraftFromUser("書きかけ")
      if stashesFirst { home.stream.stashComposer() }

      XCTAssertTrue(home.stream.submit(.stash(sending)))
      store.flushPendingComposerDrafts()

      XCTAssertEqual(try database.loadComposerDraft(scope: home.body.storageScope), moved)
      XCTAssertEqual(try database.loadComposerDraft(scope: .home), "復元対象")
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
  }

  func testUnreadHomeStashSurvivesEditsAndSendingUntilTheNextHome() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    try launch(global: global)
    let store = wc.harnessConversationStore
    let database = try store.requireDatabase()
    let saved = HarnessStashItem(seq: 1, text: "既存の控え")
    store.saveStash([saved], scope: .home)
    try database.upsertComposerDraft("!say send", scope: .home)
    try database.db.exec("ALTER TABLE home_stashes RENAME TO unreadable")
    let home = try showHome()
    XCTAssertTrue(home.body.stash.items.isEmpty)
    XCTAssertEqual(home.stream.composer.draft, "!say send")

    try database.db.exec("ALTER TABLE unreadable RENAME TO home_stashes")
    home.body.stash.add("追加分")
    XCTAssertEqual(try database.loadStash(scope: .home), [saved])
    home.stream.submitComposer()
    XCTAssertTrue(home.body.isConnecting)
    XCTAssertEqual(try database.loadStash(scope: .home), [saved])
    XCTAssertNil(try database.loadComposerDraft(scope: .home))

    wc.statusModel.onSelectHome()
    let next = try showHome()
    XCTAssertEqual(next.body.stash.items, [.init(seq: 2, text: "追加分"), saved])
    XCTAssertEqual(try database.loadStash(scope: .home), next.body.stash.items)
  }

  func testSendingFromHomeOpensTheConversationAsATabAndLeavesAnEmptyHome() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    try launch(global: global)
    let sent = try showHome()
    let tabId = try XCTUnwrap(wc.activeTab).id
    let store = wc.harnessConversationStore
    let database = try store.requireDatabase()
    let conversation = HarnessConversationScope.conversation(sent.body.conversationId)
    XCTAssertEqual(try listedHomeTabs().ids, [], "送る前の Home は、外から操作できるタブを持たない")

    sent.stream.composer.updateDraftFromUser("!say from-home")
    store.flushPendingComposerDrafts()
    XCTAssertEqual(try database.loadComposerDraft(scope: .home), "!say from-home")
    sent.stream.submitComposer()

    XCTAssertTrue(sent.body.isConnecting)
    XCTAssertNil(try database.loadComposerDraft(scope: .home))
    XCTAssertNil(try database.loadComposerDraft(scope: conversation))
    XCTAssertEqual(try listedHomeTabs().ids, [tabId])
    XCTAssertEqual(try listedHomeTabs().active, [tabId], "送った会話を見続ける")

    wc.statusModel.onSelectHome()
    let next = try showHome()
    XCTAssertNotEqual(next.body.conversationId, sent.body.conversationId)
    XCTAssertEqual(next.stream.screenMode, .draft(banner: nil))
    XCTAssertEqual(next.stream.composer.draft, "")
    XCTAssertEqual(try listedHomeTabs().ids, [tabId], "会話のタブは残る")

    sent.stream.interruptConversation()
    store.flushPendingComposerDrafts()
    XCTAssertEqual(try database.loadComposerDraft(scope: conversation), "!say from-home")
    XCTAssertNil(try database.loadComposerDraft(scope: .home))
  }

  func testStashStaysOnHomeExceptTheItemSentFromIt() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    try launch(global: global)
    let sent = try showHome()
    let remaining = try XCTUnwrap(sent.body.stash.add("次の依頼"))
    let sending = try XCTUnwrap(sent.body.stash.add("!say from-stash"))
    pumpMain(until: { sent.stream.focusCoordinator.composerTextView != nil }, "入力欄の表示")
    let textView = try XCTUnwrap(sent.stream.focusCoordinator.composerTextView)
    wc.window.makeFirstResponder(textView)
    textView.setMarkedText(
      "書きかけ", selectedRange: NSRange(location: 4, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(textView.hasMarkedText())

    XCTAssertTrue(sent.stream.submit(.stash(sending)))
    XCTAssertEqual(sent.stream.composer.draft, "書きかけ")
    XCTAssertFalse(sent.stream.composer.isComposing)

    wc.statusModel.onSelectHome()
    let next = try showHome()
    XCTAssertNotEqual(next.body.conversationId, sent.body.conversationId, "前提: 固定のタブが交代した")
    XCTAssertEqual(next.stream.displayedStashItems, [remaining])
    XCTAssertEqual(next.stream.composer.draft, "")
    let store = wc.harnessConversationStore
    let database = try store.requireDatabase()
    let scope = HarnessConversationScope.conversation(sent.body.conversationId)
    XCTAssertEqual(try store.loadStash(scope: .home), [remaining])
    XCTAssertEqual(try store.loadStash(scope: scope), [sending])
    XCTAssertNil(try store.loadComposerDraft(scope: .home))
    XCTAssertEqual(try database.loadComposerDraft(scope: scope), "書きかけ")

    sent.stream.interruptConversation()
    XCTAssertEqual(
      sent.stream.displayedStashItems.map(\.text), ["!say from-stash"],
      "接続を取り消すと、送った文は送った会話の Stash に戻る")

    XCTAssertTrue(next.stream.submit(.stash(remaining)))
    XCTAssertEqual(try store.loadStash(scope: .home), [])
    XCTAssertEqual(try store.loadStash(scope: .conversation(next.body.conversationId)), [remaining])
  }

}

extension WindowControllerHomeTests {
  func testHomeTransferSurvivesStartupPruningBeforeFirstDelivery() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    try launch(global: global)
    let sent = try showHome()
    let sending = try XCTUnwrap(sent.body.stash.add("!say from-stash"))
    sent.stream.composer.updateDraftFromUser("書きかけ")
    let id = sent.body.conversationId
    let scope = HarnessConversationScope.conversation(id)
    let store = wc.harnessConversationStore

    XCTAssertTrue(sent.stream.submit(.stash(sending)))

    XCTAssertTrue(sent.body.isConnecting)
    XCTAssertFalse(try store.requireDatabase().hasConversation(id: id.uuidString))
    let saved = try XCTUnwrap(WorkspacePersistence.load())
    let held = Set(
      saved.workspaces.flatMap { $0.tabs.compactMap { $0.conversationId?.uuidString } })
    XCTAssertTrue(held.contains(id.uuidString))
    store.close()
    let reopened = HarnessConversationStore.open(holding: held)
    defer { reopened.close() }
    XCTAssertEqual(try reopened.loadStash(scope: scope), [sending])
    XCTAssertEqual(try reopened.loadComposerDraft(scope: scope), "書きかけ")
    XCTAssertEqual(try reopened.loadStash(scope: .home), [])
    XCTAssertNil(try reopened.loadComposerDraft(scope: .home))
  }

  func testFailedWorkspaceSaveLeavesHomeDataInPlace() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    try launch(global: global)
    let sent = try showHome()
    let sending = try XCTUnwrap(sent.body.stash.add("!say from-stash"))
    let store = wc.harnessConversationStore
    let database = try store.requireDatabase()
    sent.stream.composer.updateDraftFromUser("保存済み")
    store.flushPendingComposerDrafts()
    sent.stream.composer.updateDraftFromUser("編集中")
    let previous = WorkspacePersistence.fileURLOverride
    defer { WorkspacePersistence.fileURLOverride = previous }
    WorkspacePersistence.fileURLOverride = TestScratch.caseDir.appendingPathComponent(
      "missing/workspaces.json")

    XCTAssertTrue(sent.stream.submit(.stash(sending)))
    store.flushPendingComposerDrafts()

    XCTAssertEqual(try database.loadStash(scope: .home), [sending])
    XCTAssertEqual(try database.loadComposerDraft(scope: .home), "保存済み")
    XCTAssertEqual(try database.loadStash(scope: sent.body.storageScope), [])
    XCTAssertNil(try database.loadComposerDraft(scope: sent.body.storageScope))
  }

  func testFailedHomeTransferPreservesStoredDataWithoutDuplicatingItOnTheNewHome() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    try launch(global: global)
    let sent = try showHome()
    let sending = try XCTUnwrap(sent.body.stash.add("!say from-stash"))
    let store = wc.harnessConversationStore
    let database = try store.requireDatabase()
    let conversation = HarnessConversationScope.conversation(sent.body.conversationId)
    sent.stream.composer.updateDraftFromUser("保存済み")
    store.flushPendingComposerDrafts()
    sent.stream.composer.updateDraftFromUser("編集中")
    try database.db.exec(
      """
      CREATE TEMP TRIGGER reject_transfer BEFORE INSERT ON composer_drafts
      BEGIN SELECT RAISE(ABORT, '移管失敗'); END;
      """)

    XCTAssertTrue(sent.stream.submit(.stash(sending)))
    try database.db.exec("DROP TRIGGER reject_transfer")
    store.flushPendingComposerDrafts()
    wc.statusModel.onSelectHome()
    let next = try showHome()

    XCTAssertEqual(next.stream.displayedStashItems, [])
    XCTAssertEqual(next.stream.composer.draft, "")
    XCTAssertEqual(sent.stream.composer.draft, "編集中")
    XCTAssertEqual(try database.loadStash(scope: .home), [sending])
    XCTAssertEqual(try database.loadComposerDraft(scope: .home), "保存済み")
    XCTAssertEqual(try database.loadStash(scope: conversation), [])
    XCTAssertNil(try database.loadComposerDraft(scope: conversation))
  }

  func testASendThatCannotStartStaysOnHomeUntilTheAdapterIsConfigured() throws {
    try launch()
    let home = try showHome()
    let tab = try XCTUnwrap(wc.activeTab)

    home.stream.composer.updateDraftFromUser("!say kept")
    home.stream.submitComposer()

    XCTAssertEqual(try listedHomeTabs().ids, [])
    XCTAssertTrue(wc.activeTab === tab)
    XCTAssertEqual(home.stream.composer.draft, "!say kept")
    guard case .draft(.some) = home.stream.screenMode else {
      return XCTFail("Home の画面のまま理由を示す: \(home.stream.screenMode)")
    }

    wc.session.applySetting(
      SettingChange(SettingKeys.harnessAdapterCommandClaude, fakeACPCommand()), scope: .global)

    XCTAssertTrue(home.body.isConnecting, "同じ文で自動で始まる")
    XCTAssertEqual(home.stream.composer.draft, "")
    XCTAssertEqual(try listedHomeTabs().ids, [tab.id])
  }

  func testReturningToHomeFollowsTheLatestSelectionUnlessADraftIsBeingWritten() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    global[SettingKeys.harnessAdapterCommandCodex] = fakeACPCommand(cliStyle: "codex")
    try launch(global: global)
    func selectElsewhere(_ kind: HarnessAgentKind) throws {
      wc.session.switchWorkspace(to: 0)
      try wc.harnessConfigStore.recordManualSelection(kind: kind, model: nil)
    }
    try selectElsewhere(.claude)
    let home = try showHome()
    XCTAssertEqual(home.body.draftConfig?.kind, .claude, "前提: 直近の選択で開く")

    try selectElsewhere(.codex)
    _ = try showHome()
    nextTurn()
    XCTAssertEqual(home.body.draftConfig?.kind, .codex)

    home.stream.composer.updateDraftFromUser("書きかけ")
    try selectElsewhere(.claude)
    _ = try showHome()
    nextTurn()
    XCTAssertEqual(home.body.draftConfig?.kind, .codex, "書きかけの文の送り先を変えない")
    XCTAssertEqual(home.stream.composer.draft, "書きかけ")
  }
}
