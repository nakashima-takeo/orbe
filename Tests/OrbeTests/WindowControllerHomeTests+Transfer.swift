import OrbeTestSupport
import XCTest

@testable import Orbe

extension WindowControllerHomeTests {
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

      XCTAssertEqual(try database.loadComposerDraft(scope: home.body.storageScope), moved)
      XCTAssertEqual(try database.loadComposerDraft(scope: .home), "復元対象")
      Support.shutdownAll(wc.harnessHubRegistry)
      wc.session.finalizeHarnessForTermination()
    }
  }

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
    WorkspacePersistence.fileURLOverride = previous
    try sendFromTheNextHomeWithoutADraft()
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
    try rejectHomeTransfer(in: database)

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
    try sendFromTheNextHomeWithoutADraft()
  }

  func testQuittingAfterAFailedHomeTransferBringsTheStoredDraftBack() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    try launch(global: global)
    let sent = try showHome()
    let sending = try XCTUnwrap(sent.body.stash.add("!say from-stash"))
    let store = wc.harnessConversationStore
    let database = try store.requireDatabase()
    sent.stream.composer.updateDraftFromUser("保存済み")
    store.flushPendingComposerDrafts()
    try rejectHomeTransfer(in: database)
    XCTAssertTrue(sent.stream.submit(.stash(sending)))
    try database.db.exec("DROP TRIGGER reject_transfer")

    Support.shutdownAll(wc.harnessHubRegistry)
    wc.session.finalizeHarnessForTermination()
    wc.session.flushSave()
    wc = WindowController(window: OrbeWindowFake())

    XCTAssertEqual(try showHome().stream.composer.draft, "保存済み")
  }

  func testSendingAfterTheWindowIsReleasedMovesTheStoredHomeDraft() throws {
    var global = SettingsLayer()
    global[SettingKeys.harnessAdapterCommandClaude] = fakeACPCommand()
    try launch(global: global)
    let session: SessionController = wc.session
    defer {
      Support.shutdownAll(session.harnessHubRegistry)
      session.finalizeHarnessForTermination()
    }
    let body = try autoreleasepool {
      let home = try showHome()
      home.stream.composer.updateDraftFromUser("書きかけ")
      return home.body
    }
    let sending = try XCTUnwrap(body.stash.add("!say from-stash"))
    let tab = try XCTUnwrap(session.store.home).tab
    weak var window = wc
    wc = nil
    pumpMain(until: { window == nil }, "画面の解放")

    XCTAssertTrue(session.submitFreshFirstInput(.stash(sending), for: tab))

    let store = session.harnessConversationStore
    XCTAssertEqual(try store.loadComposerDraft(scope: body.storageScope), "書きかけ")
    XCTAssertNil(try store.loadComposerDraft(scope: .home))
  }

  private func rejectHomeTransfer(in database: HarnessConversationDatabase) throws {
    try database.db.exec(
      """
      CREATE TEMP TRIGGER reject_transfer BEFORE INSERT ON composer_drafts
      BEGIN SELECT RAISE(ABORT, '移管失敗'); END;
      """)
  }

  private func sendFromTheNextHomeWithoutADraft() throws {
    wc.statusModel.onSelectHome()
    let home = try showHome()
    XCTAssertEqual(home.stream.composer.draft, "")
    let sending = try XCTUnwrap(home.body.stash.add("!say second"))

    XCTAssertTrue(home.stream.submit(.stash(sending)))

    let database = try wc.harnessConversationStore.requireDatabase()
    XCTAssertEqual(try database.loadStash(scope: home.body.storageScope), [sending])
    XCTAssertNil(
      try database.loadComposerDraft(scope: home.body.storageScope), "前の会話の書きかけを移さない")
    XCTAssertNil(try database.loadComposerDraft(scope: .home))
  }
}
