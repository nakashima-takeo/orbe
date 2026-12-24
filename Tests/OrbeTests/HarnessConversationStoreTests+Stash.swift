import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話 DB の Stash（v5 の `stashes`）の契約——置換保存・会話の作成との同時保存・未保存の控え・v4 からの移行・
/// 会話との連動削除——を守る。
///
/// 壊れると何が起きるか: 会話の最初の送信で Stash が失われる、送信済みの Stash が再起動後に現れる、スキーマの更新で
/// 既存の会話履歴が退避される、保存されない Stash が確認なしに失われる。
extension HarnessConversationStoreTests {
  private static let items = [
    HarnessStashItem(seq: 3, text: "三件目\n2 行目"), HarnessStashItem(seq: 1, text: " 一件目 "),
  ]

  /// 会話の行があれば即座に置き換えて再起動後も同じ並びと原文で読め、会話の更新時刻は動かない。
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

  /// 会話の行が無い間は DB に何も書かずに控えておき、会話の最初の同期で一緒に保存して控えを消す。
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

  /// 未保存の件数は会話ごとに数え、空にすると 0 になり、破棄は指定した会話だけに効く。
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

  /// 書き込みに失敗した一覧は空でも控えに残し、次の同期で書く（取り除いた Stash を DB に残さない）。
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

  /// 同期が失敗したトランザクションでは Stash も書かれず、控えに残る。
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

  /// U+0000 を含む文を控えていても、会話の最初の同期を止めずに保存する。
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

  /// DB を使えない間も未保存として数え、読込は空の一覧ではなくエラーにする。
  func testUnavailableDatabaseHoldsStashAndRefusesLoad() {
    let store = HarnessConversationStore(opening: .refused("test"))
    let id = UUID().uuidString
    store.saveStash(Self.items, conversationId: id)
    XCTAssertEqual(store.unsavedStashCount(conversationId: id), 2)
    XCTAssertThrowsError(try store.loadStash(conversationId: id))
  }

  /// 閉じた会話の Stash は会話とともに残り、保持上限による削除で会話とともに消える。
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

  /// v4 の会話 DB を開くと退避せず現行の版へ移行し、既存の会話をそのまま読め、Stash を保存できる。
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
