import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  private static let items = [
    HarnessStashItem(seq: 3, text: "三件目\n2 行目"), HarnessStashItem(seq: 1, text: " 一件目 "),
  ]

  func testStashReplacesImmediatelyWithoutTouchingConversationUpdatedAt() throws {
    let id = UUID()
    let scope = HarnessConversationScope.conversation(id)
    let store = openStore()
    defer { store.close() }
    let database = try store.requireDatabase()
    _ = seedConversation(in: store, id: id.uuidString)
    store.saveStash([HarnessStashItem(seq: 2, text: "旧")], scope: scope)

    store.saveStash(Self.items, scope: scope)

    XCTAssertEqual(try database.loadStash(scope: scope), Self.items)
    XCTAssertEqual(try store.loadConversation(id: id.uuidString).updatedAt, Self.baseTime)
    store.saveStash([], scope: scope)
    XCTAssertEqual(try database.loadStash(scope: scope), [])
  }

  func testComposerDraftsAreSavedTogetherOneSecondAfterTheLastEdit() throws {
    let clock = ManualClock()
    let store = HarnessConversationStore(
      opening: HarnessConversationPersistence.open(), clock: clock.makeTimers().clock)
    defer { store.close() }
    let database = try store.requireDatabase()
    let scope = HarnessConversationScope.conversation(UUID())

    store.scheduleComposerDraftSave("ホーム", scope: .home)
    store.scheduleComposerDraftSave("初稿", scope: scope)
    clock.advance(by: 0.5)
    store.scheduleComposerDraftSave("改稿", scope: scope)
    clock.advance(by: 0.5)

    XCTAssertEqual(try store.loadComposerDraft(scope: scope), "改稿")
    XCTAssertNil(try database.loadComposerDraft(scope: scope))
    XCTAssertNil(try database.loadComposerDraft(scope: .home))
    clock.advance(by: 0.5)
    XCTAssertEqual(try database.loadComposerDraft(scope: scope), "改稿")
    XCTAssertEqual(try database.loadComposerDraft(scope: .home), "ホーム")
  }

  func testFailedDraftFlushRetainsEditsAndDeletionsForSyncAndShutdown() throws {
    let clock = ManualClock()
    let store = HarnessConversationStore(
      opening: HarnessConversationPersistence.open(), clock: clock.makeTimers().clock)
    let id = UUID()
    let scope = HarnessConversationScope.conversation(id)
    do {
      let database = try store.requireDatabase()
      try database.upsertComposerDraft("消去前", scope: .home)
      store.scheduleComposerDraftSave(nil, scope: .home)
      store.scheduleComposerDraftSave("改稿", scope: scope)
      try database.db.exec("PRAGMA query_only = ON")
      clock.advance(by: HarnessConversationStore.composerDraftSaveDelay)
      XCTAssertEqual(clock.scheduled, [])
      XCTAssertEqual(try database.loadComposerDraft(scope: .home), "消去前")
      XCTAssertNil(try database.loadComposerDraft(scope: scope))
      XCTAssertNil(try store.loadComposerDraft(scope: .home))
      XCTAssertEqual(try store.loadComposerDraft(scope: scope), "改稿")

      try database.db.exec("PRAGMA query_only = OFF")
      _ = seedConversation(in: store, id: id.uuidString)
      XCTAssertEqual(try database.loadComposerDraft(scope: scope), "改稿")
      XCTAssertEqual(try database.loadComposerDraft(scope: .home), "消去前")
    }
    store.close()
    let reopened = openStore()
    defer { reopened.close() }
    XCTAssertNil(try reopened.loadComposerDraft(scope: .home))
    XCTAssertEqual(try reopened.loadComposerDraft(scope: scope), "改稿")
  }

  func testUnstartedConversationKeepsDraftsAcrossRestartAndFirstSync() throws {
    let id = UUID()
    let scope = HarnessConversationScope.conversation(id)
    let store = openStore()
    store.saveStash(Self.items, scope: scope)
    store.scheduleComposerDraftSave("書きかけ", scope: scope)
    XCTAssertEqual(try store.listConversations(), [])
    store.close()

    let reopened = openStore(holding: [id.uuidString.lowercased()])
    defer { reopened.close() }
    let database = try reopened.requireDatabase()
    XCTAssertEqual(try reopened.loadStash(scope: scope), Self.items)
    XCTAssertEqual(try reopened.loadComposerDraft(scope: scope), "書きかけ")

    reopened.scheduleComposerDraftSave(nil, scope: scope)
    XCTAssertNil(try reopened.loadComposerDraft(scope: scope))
    XCTAssertEqual(try database.loadComposerDraft(scope: scope), "書きかけ")
    _ = seedConversation(in: reopened, id: id.uuidString)
    XCTAssertEqual(try reopened.loadStash(scope: scope), Self.items)
    XCTAssertNil(try database.loadComposerDraft(scope: scope))
  }

  func testStartupPrunesOnlyOrphanedDraftsWhenWorkspacesAreReadable() throws {
    let saved = UUID()
    let orphanedStash = HarnessConversationScope.conversation(UUID())
    let orphanedDraft = HarnessConversationScope.conversation(UUID())
    let store = openStore()
    _ = seedConversation(in: store, id: saved.uuidString)
    store.markClosed(
      id: saved.uuidString, closure: .init(closedAt: Self.baseTime, origin: .gesture))
    let retained: [HarnessConversationScope] = [.home, .conversation(saved)]
    for scope in retained {
      store.saveStash(Self.items, scope: scope)
      store.scheduleComposerDraftSave("本文", scope: scope)
    }
    store.saveStash(Self.items, scope: orphanedStash)
    store.scheduleComposerDraftSave("未発言", scope: orphanedDraft)
    store.close()

    let protected = openStore(pruneOnOpen: false)
    XCTAssertEqual(try protected.loadStash(scope: orphanedStash), Self.items)
    XCTAssertEqual(try protected.loadComposerDraft(scope: orphanedDraft), "未発言")
    protected.close()

    let pruned = openStore()
    defer { pruned.close() }
    XCTAssertEqual(try pruned.loadStash(scope: orphanedStash), [])
    XCTAssertNil(try pruned.loadComposerDraft(scope: orphanedDraft))
    for scope in retained {
      XCTAssertEqual(try pruned.loadStash(scope: scope), Self.items, "\(scope)")
      XCTAssertEqual(try pruned.loadComposerDraft(scope: scope), "本文", "\(scope)")
    }
  }

  func testFailedStashReplacementPreservesStoredItemsUntilNextEdit() throws {
    let store = openStore()
    defer { store.close() }
    let id = UUID()
    let scope = HarnessConversationScope.conversation(id)
    store.saveStash(Self.items, scope: scope)
    let database = try XCTUnwrap(store.database)
    try database.db.exec("PRAGMA query_only = ON;")
    store.saveStash([], scope: scope)
    try database.db.exec("PRAGMA query_only = OFF;")
    _ = seedConversation(in: store, id: id.uuidString)
    XCTAssertEqual(try store.loadStash(scope: scope), Self.items)
    store.saveStash([], scope: scope)
    XCTAssertEqual(try store.loadStash(scope: scope), [])
  }

  func testFailedDraftWriteRollsBackFirstSyncAndKeepsTheDraftForRetry() throws {
    let store = openStore()
    defer { store.close() }
    let database = try store.requireDatabase()
    let id = UUID()
    let scope = HarnessConversationScope.conversation(id)
    let batch = HarnessConversationStore.ConversationSyncBatch(
      conversationId: id.uuidString, cwd: "/repo/wt", workspaceId: Self.defaultWorkspaceId,
      workspaceRootPath: "/repo", title: "初回会話", createdAt: Self.baseTime,
      updatedAt: Self.baseTime, clearClosure: false, sessions: [makeRootItem()])
    store.saveStash(Self.items, scope: scope)
    store.scheduleComposerDraftSave("本文", scope: scope)
    try database.db.exec(
      """
      CREATE TEMP TRIGGER reject_draft BEFORE INSERT ON composer_drafts
      BEGIN SELECT RAISE(ABORT, '書き込み失敗'); END;
      """)

    XCTAssertFalse(store.syncConversation(batch))

    XCTAssertEqual(try store.listConversations(), [])
    XCTAssertEqual(try store.loadStash(scope: scope), Self.items)
    XCTAssertEqual(try store.loadComposerDraft(scope: scope), "本文")
    XCTAssertNil(try database.loadComposerDraft(scope: scope))
    try database.db.exec("DROP TRIGGER reject_draft")
    XCTAssertTrue(store.syncConversation(batch))
    XCTAssertEqual(try database.loadComposerDraft(scope: scope), "本文")
  }

  func testTabCloseDisconnectsOnCorruptionBeforeWritingDrafts() throws {
    var faults: [String] = []
    let store = openStore(onFault: { faults.append($0) })
    defer { store.close() }
    let id = UUID()
    let scope = HarnessConversationScope.conversation(id)
    let database = try store.requireDatabase()
    store.saveStash(Self.items, scope: scope)
    try database.upsertComposerDraft("保存済み", scope: scope)
    store.scheduleComposerDraftSave("編集中", scope: scope)
    store.unsavedChanges[id.uuidString] = .init(contents: [
      { _ in throw HarnessConversationDatabase.corrupt("broken conversation") }
    ])

    store.finalizeTabClose(conversationId: id, isHeldByJob: false)

    XCTAssertFalse(store.isAvailable)
    XCTAssertEqual(
      faults, ["harness conversation database broke while running: SQLite 11: broken conversation"])
    XCTAssertTrue(store.pendingComposerDrafts.isEmpty)
    XCTAssertEqual(try database.loadStash(scope: scope), Self.items)
    XCTAssertEqual(try database.loadComposerDraft(scope: scope), "保存済み")
  }

  func testTabClosePreservesDraftsWhenConversationLookupFailsTemporarily() throws {
    let store = openStore()
    defer { store.close() }
    let database = try store.requireDatabase()
    let id = UUID()
    let scope = HarnessConversationScope.conversation(id)
    store.saveStash(Self.items, scope: scope)
    store.scheduleComposerDraftSave("編集中", scope: scope)
    try database.db.exec("ALTER TABLE conversations RENAME TO unreadable")

    store.finalizeTabClose(conversationId: id, isHeldByJob: false)

    XCTAssertTrue(store.isAvailable)
    XCTAssertEqual(try database.loadStash(scope: scope), Self.items)
    XCTAssertEqual(try database.loadComposerDraft(scope: scope), "編集中")
  }

  func testReadingCorruptStashDisconnectsTheStoreAndStopsDraftReads() throws {
    let store = openStore()
    defer { store.close() }
    let id = UUID()
    try store.requireDatabase().db.run("INSERT INTO stashes VALUES (?, 1, X'41')", [.uuid(id)])

    XCTAssertThrowsError(try store.loadStash(scope: .conversation(id)))

    XCTAssertFalse(store.isAvailable)
    XCTAssertThrowsError(try store.loadStash(scope: .home))
    XCTAssertThrowsError(try store.loadComposerDraft(scope: .home))
  }

  func testV4MigrationAddsStashesWithoutLoss() throws {
    let id = UUID()
    let before: HarnessSavedConversation
    do {
      let store = openStore()
      _ = seedConversation(
        in: store, id: id.uuidString, title: "v4既存会話", children: [makeChildItem()])
      before = try store.loadConversation(id: id.uuidString)
      store.close()
    }
    try replaceWithV5Database()
    do {
      let raw = try rawDatabase()
      try raw.exec("DROP TABLE stashes; PRAGMA user_version = 4;")
    }
    do {
      let store = openStore()
      defer { store.close() }
      XCTAssertEqual(try quarantinedNames(), [], "v4 からの移行で退避が発生しない")
      XCTAssertEqual(try store.loadConversation(id: id.uuidString), before)
      store.saveStash(Self.items, scope: .conversation(id))
      XCTAssertEqual(try store.loadStash(scope: .conversation(id)), Self.items)
    }
  }
}
