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
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: id.uuidString)
      store.saveStash([HarnessStashItem(seq: 2, text: "旧")], scope: scope)
      store.saveStash(Self.items, scope: scope)
      store.close()
    }
    let store = openStore()
    defer { store.close() }
    XCTAssertEqual(try store.loadStash(scope: scope), Self.items)
    XCTAssertEqual(try store.loadConversation(id: id.uuidString).updatedAt, Self.baseTime)
    store.saveStash([], scope: scope)
    XCTAssertEqual(try store.loadStash(scope: scope), [])
  }

  func testUnstartedConversationKeepsDraftsAcrossRestartAndFirstSync() throws {
    let id = UUID()
    let scope = HarnessConversationScope.conversation(id)
    let store = openStore()
    store.saveStash(Self.items, scope: scope)
    store.scheduleComposerDraftSave("書きかけ", scope: scope)
    XCTAssertEqual(try store.listConversations(), [])
    XCTAssertEqual(try store.loadStash(scope: scope), Self.items)
    store.close()

    let reopened = openStore(holding: [id.uuidString.lowercased()])
    defer { reopened.close() }
    XCTAssertEqual(try reopened.loadStash(scope: scope), Self.items)
    XCTAssertEqual(try reopened.loadComposerDraft(scope: scope), "書きかけ")
    reopened.scheduleComposerDraftSave(nil, scope: scope)
    XCTAssertNil(try reopened.loadComposerDraft(scope: scope))
    _ = seedConversation(in: reopened, id: id.uuidString)
    XCTAssertEqual(try reopened.loadStash(scope: scope), Self.items)
    XCTAssertNil(try reopened.database?.loadComposerDraft(scope: scope))
    XCTAssertTrue(reopened.pendingComposerDrafts.isEmpty)
  }

  func testUnstartedDraftsAreRemovedOnlyForClosedOrOrphanedTabs() throws {
    let closed = UUID()
    let orphan = HarnessConversationScope.conversation(UUID())
    let store = openStore()
    for scope in [HarnessConversationScope.home, .conversation(closed), orphan] {
      store.saveStash(Self.items, scope: scope)
      store.scheduleComposerDraftSave("本文", scope: scope)
    }
    store.flushPendingComposerDrafts()
    store.scheduleComposerDraftSave("変更", scope: .conversation(closed))
    store.finalizeTabClose(conversationId: closed)
    store.close()

    let protected = openStore(pruneOnOpen: false)
    XCTAssertEqual(try protected.loadStash(scope: .conversation(closed)), [])
    XCTAssertNil(try protected.loadComposerDraft(scope: .conversation(closed)))
    XCTAssertEqual(try protected.loadStash(scope: orphan), Self.items)
    XCTAssertEqual(try protected.loadComposerDraft(scope: orphan), "本文")
    protected.close()

    let pruned = openStore()
    defer { pruned.close() }
    XCTAssertEqual(try pruned.loadStash(scope: orphan), [])
    XCTAssertNil(try pruned.loadComposerDraft(scope: orphan))
    XCTAssertEqual(try pruned.loadStash(scope: .home), Self.items)
    XCTAssertEqual(try pruned.loadComposerDraft(scope: .home), "本文")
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

  func testFailedSyncPreservesStoredStashAndPendingDraft() throws {
    let store = openStore()
    defer { store.close() }
    let id = UUID()
    let scope = HarnessConversationScope.conversation(id)
    store.saveStash(Self.items, scope: scope)
    store.scheduleComposerDraftSave("本文", scope: scope)
    XCTAssertFalse(
      store.syncConversation(
        .init(
          conversationId: id.uuidString, cwd: "/repo/wt", workspaceId: Self.defaultWorkspaceId,
          workspaceRootPath: "/repo", title: "失敗", createdAt: Self.baseTime,
          updatedAt: Self.baseTime, clearClosure: false,
          sessions: [makeRootItem(startSeq: 5)])))
    XCTAssertEqual(try store.loadStash(scope: scope), Self.items)
    XCTAssertEqual(try store.loadComposerDraft(scope: scope), "本文")
    XCTAssertNil(try store.database?.loadComposerDraft(scope: scope))
  }

  func testStashContainingNulDoesNotBlockConversationSync() throws {
    let store = openStore()
    defer { store.close() }
    let id = UUID()
    let stash = HarnessStash()
    stash.add("\0端末から貼った文")
    store.saveStash(stash.items, scope: .conversation(id))
    _ = seedConversation(in: store, id: id.uuidString)
    XCTAssertEqual(try store.loadStash(scope: .conversation(id)), stash.items)
  }

  func testUnavailableDatabaseRefusesDraftReads() {
    let store = HarnessConversationStore(opening: .refused("test"))
    store.saveStash(Self.items, scope: .home)
    XCTAssertThrowsError(try store.loadStash(scope: .home))
    XCTAssertThrowsError(try store.loadComposerDraft(scope: .home))
  }

  func testDraftsStayWithClosedConversationAndAreRemovedWithIt() throws {
    let store = openStore()
    defer { store.close() }
    let id = UUID()
    let scope = HarnessConversationScope.conversation(id)
    _ = seedConversation(in: store, id: id.uuidString)
    store.saveStash(Self.items, scope: scope)
    store.scheduleComposerDraftSave("本文", scope: scope)
    store.markClosed(id: id.uuidString, closure: .init(closedAt: Self.baseTime, origin: .gesture))
    store.finalizeTabClose(conversationId: id)
    XCTAssertEqual(try store.loadStash(scope: scope), Self.items)
    XCTAssertEqual(try store.database?.loadComposerDraft(scope: scope), "本文")
    store.scheduleComposerDraftSave("変更", scope: scope)
    XCTAssertEqual(store.pruneClosedConversations(limit: 0), 1)
    store.flushPendingComposerDrafts()
    XCTAssertEqual(try store.loadStash(scope: scope), [])
    XCTAssertNil(try store.loadComposerDraft(scope: scope))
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
