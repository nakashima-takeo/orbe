import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  private static let items = [
    HarnessStashItem(seq: 3, text: "三件目\n2 行目"), HarnessStashItem(seq: 1, text: " 一件目 "),
  ]

  func testStashReplacesImmediatelyWithoutTouchingConversationUpdatedAt() throws {
    let id = UUID().uuidString
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: id)
      store.saveStash([HarnessStashItem(seq: 2, text: "旧")], conversationId: id)
      store.saveStash(Self.items, conversationId: id.lowercased())
      XCTAssertEqual(store.unsavedStashCount, 0)
      store.close()
    }
    let store = openStore()
    defer { store.close() }
    XCTAssertEqual(try store.loadStash(conversationId: id), Self.items)
    XCTAssertEqual(try store.loadConversation(id: id).updatedAt, Self.baseTime)
    store.saveStash([], conversationId: id)
    XCTAssertEqual(try store.loadStash(conversationId: id), [])
  }

  func testStashOfUnstartedConversationIsWrittenWithFirstSync() throws {
    let store = openStore()
    defer { store.close() }
    let id = UUID().uuidString
    store.saveStash(Self.items, conversationId: id)
    XCTAssertEqual(try store.listConversations(), [], "未発言の会話のレコードは作らない")
    XCTAssertEqual(store.unsavedStashCount(conversationId: id), 2)

    _ = seedConversation(in: store, id: id)
    XCTAssertEqual(try store.loadStash(conversationId: id), Self.items)
    XCTAssertEqual(store.unsavedStashCount, 0)
  }

  func testUnsavedStashCountsAndDiscardPerConversation() {
    let store = openStore()
    defer { store.close() }
    let first = UUID().uuidString
    let second = UUID().uuidString
    store.saveStash(Self.items, conversationId: first)
    store.saveStash([Self.items[0]], conversationId: second)
    XCTAssertEqual(store.unsavedStashCount, 3)
    store.discardUnsavedStash(conversationId: first.lowercased())
    XCTAssertEqual(store.unsavedStashCount, 1)
    store.saveStash([], conversationId: second)
    XCTAssertEqual(store.unsavedStashCount, 0)
  }

  func testFailedReplacementIsRetriedByNextSyncEvenWhenEmpty() throws {
    let store = openStore()
    defer { store.close() }
    let id = seedConversation(in: store)
    store.saveStash(Self.items, conversationId: id)
    let database = try XCTUnwrap(store.database)
    try database.db.exec("PRAGMA query_only = ON;")
    store.saveStash([], conversationId: id)
    try database.db.exec("PRAGMA query_only = OFF;")
    XCTAssertEqual(try store.loadStash(conversationId: id), Self.items, "書き込みは失敗している")

    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id, cwd: "/repo/wt", workspaceId: Self.defaultWorkspaceId,
          workspaceRootPath: "/repo", title: "初回会話", createdAt: Self.baseTime,
          updatedAt: Self.baseTime, clearClosure: false,
          sessions: [makeRootItem(startSeq: 1)])))
    XCTAssertEqual(try store.loadStash(conversationId: id), [])
  }

  func testFailedSyncKeepsUnsavedStash() throws {
    let store = openStore()
    defer { store.close() }
    let id = UUID().uuidString
    store.saveStash(Self.items, conversationId: id)
    XCTAssertFalse(
      store.syncConversation(
        .init(
          conversationId: id, cwd: "/repo/wt", workspaceId: Self.defaultWorkspaceId,
          workspaceRootPath: "/repo", title: "失敗", createdAt: Self.baseTime,
          updatedAt: Self.baseTime, clearClosure: false,
          sessions: [makeRootItem(startSeq: 5)])))
    XCTAssertEqual(store.unsavedStashCount(conversationId: id), 2)
    XCTAssertEqual(try store.loadStash(conversationId: id), [])
  }

  func testStashContainingNulDoesNotBlockConversationSync() throws {
    let store = openStore()
    defer { store.close() }
    let id = UUID().uuidString
    let stash = HarnessStash()
    stash.add("\0端末から貼った文")
    store.saveStash(stash.items, conversationId: id)
    _ = seedConversation(in: store, id: id)
    XCTAssertEqual(store.unsavedStashCount, 0)
    XCTAssertEqual(try store.loadStash(conversationId: id), stash.items)
  }

  func testUnavailableDatabaseHoldsStashAndRefusesLoad() {
    let store = HarnessConversationStore(opening: .refused("test"))
    let id = UUID().uuidString
    store.saveStash(Self.items, conversationId: id)
    XCTAssertEqual(store.unsavedStashCount(conversationId: id), 2)
    XCTAssertThrowsError(try store.loadStash(conversationId: id))
  }

  func testStashStaysWithClosedConversationAndIsRemovedWithIt() throws {
    let store = openStore()
    defer { store.close() }
    let id = seedConversation(in: store)
    store.saveStash(Self.items, conversationId: id)
    store.markClosed(id: id, closure: .init(closedAt: Self.baseTime, origin: .gesture))
    XCTAssertEqual(try store.loadStash(conversationId: id), Self.items)
    XCTAssertEqual(store.pruneClosedConversations(limit: 0), 1)
    XCTAssertEqual(try store.loadStash(conversationId: id), [])
  }

  func testV4MigrationAddsStashesWithoutLoss() throws {
    let id = UUID().uuidString
    let before: HarnessSavedConversation
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: id, title: "v4既存会話", children: [makeChildItem()])
      before = try store.loadConversation(id: id)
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
      XCTAssertEqual(try store.loadConversation(id: id), before)
      store.saveStash(Self.items, conversationId: id)
      XCTAssertEqual(try store.loadStash(conversationId: id), Self.items)
    }
  }
}
