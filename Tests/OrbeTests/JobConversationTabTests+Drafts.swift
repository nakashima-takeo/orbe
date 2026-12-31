import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobConversationTabTests {
  func testJobRebindRetriesFailedDraftLoadAndKeepsSubsequentEdits() throws {
    let id = try start("!permission deploy")
    let notice = try XCTUnwrap(awaitJobPill().jobNotice)
    try closeTab(of: notice)
    let conversation = try XCTUnwrap(notice.wait?.conversation)
    let scope = HarnessConversationScope.conversation(conversation)
    let store = wc.harnessConversationStore
    let database = try store.requireDatabase()
    store.saveStash([.init(seq: 7, text: "既存")], scope: scope)
    try database.upsertComposerDraft("保存済み", scope: scope)
    try database.db.exec("ALTER TABLE composer_drafts RENAME TO unreadable")

    wc.openConversation(of: notice)
    let body = try XCTUnwrap(wc.visibleTab?.harnessBody)
    guard case .unavailable(.loadFailed) = body.binding else {
      return XCTFail("一時的な読み込み失敗時は操作を保留する")
    }
    XCTAssertTrue(store.isAvailable)
    try database.db.exec("ALTER TABLE unreadable RENAME TO composer_drafts")
    runner.harness.onHubChange?(conversation)

    XCTAssertTrue(body.isHeldByJob)
    let composer = try XCTUnwrap(wc.harnessHost(of: body)?.streamModel?.composer)
    XCTAssertEqual(composer.draft, "保存済み")
    body.stash.add("追加")
    XCTAssertEqual(try database.loadStash(scope: scope).map(\.text), ["追加", "既存"])
    try database.db.exec("PRAGMA query_only = ON")
    body.stash.update(seq: 7, text: "編集中")
    try database.db.exec("PRAGMA query_only = OFF")
    try allow(in: body)
    try awaitRun(id)
    _ = try tabHub(of: body)
    XCTAssertEqual(body.stash.items.map(\.text), ["追加", "編集中"])
  }

  func testJobInquiryCanBeAnsweredWhenDraftLoadDisconnectsTheDatabase() throws {
    let id = try start("!permission deploy")
    let notice = try XCTUnwrap(awaitJobPill().jobNotice)
    try closeTab(of: notice)
    let conversation = try XCTUnwrap(notice.wait?.conversation)
    let store = wc.harnessConversationStore
    store.saveStash([.init(seq: 1, text: "控え")], scope: .conversation(conversation))
    try store.requireDatabase().db.run(
      "INSERT INTO composer_drafts VALUES (?, CAST(X'FF' AS TEXT))", [.uuid(conversation)])

    wc.openConversation(of: notice)

    XCTAssertFalse(store.isAvailable)
    let body = try XCTUnwrap(wc.visibleTab?.harnessBody)
    XCTAssertTrue(body.isHeldByJob)
    XCTAssertTrue(body.stash.items.isEmpty)
    try allow(in: body)
    try awaitRun(id)
    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .succeeded)
  }

  func testAWaitingConversationIsAnsweredWithoutTheConversationDatabase() throws {
    let id = try start("!permission deploy")
    let notice = try XCTUnwrap(awaitJobPill().jobNotice)
    try closeTab(of: notice)
    wc.harnessConversationStore.close()

    wc.openConversation(of: notice)
    try allow(in: XCTUnwrap(wc.visibleTab?.harnessBody))

    try awaitRun(id)
    XCTAssertEqual(try runner.store.run(id)?.run.get().status, .succeeded)
  }

  func testClosingJobTabBeforeFirstSuccessfulSyncKeepsDrafts() throws {
    let store = wc.harnessConversationStore
    let database = try store.requireDatabase()
    try database.db.exec(
      """
      CREATE TEMP TRIGGER reject_sync BEFORE INSERT ON conversations
      BEGIN SELECT RAISE(ABORT, '初回同期失敗'); END;
      """)
    _ = try start("!permission deploy")
    wc.openConversation(of: try XCTUnwrap(awaitJobPill().jobNotice))
    let tab = try XCTUnwrap(wc.visibleTab)
    let body = try XCTUnwrap(tab.harnessBody)
    let scope = HarnessConversationScope.conversation(body.conversationId)
    XCTAssertTrue(body.isHeldByJob)
    XCTAssertFalse(try database.hasConversation(id: body.conversationId.uuidString))
    XCTAssertNil(store.unsavedChanges[body.conversationId.uuidString])
    body.stash.add("次の依頼")
    wc.harnessHost(of: body)?.streamModel?.composer.updateDraftFromUser("書きかけ")

    wc.closeTab(tab)
    try database.db.exec("DROP TRIGGER reject_sync")

    XCTAssertFalse(wc.store.containsHarnessConversation(body.conversationId))
    XCTAssertEqual(try database.loadStash(scope: scope).map(\.text), ["次の依頼"])
    XCTAssertEqual(try database.loadComposerDraft(scope: scope), "書きかけ")
  }
}
