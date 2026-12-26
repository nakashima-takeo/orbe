import OrbeTestSupport
import XCTest

@testable import Orbe

extension JobConversationTabTests {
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
    body.hostView.streamModel?.composer.updateDraftFromUser("書きかけ")

    wc.closeTab(tab, origin: .gesture)
    try database.db.exec("DROP TRIGGER reject_sync")

    XCTAssertFalse(wc.store.containsHarnessConversation(body.conversationId))
    XCTAssertEqual(try database.loadStash(scope: scope).map(\.text), ["次の依頼"])
    XCTAssertEqual(try database.loadComposerDraft(scope: scope), "書きかけ")
  }
}
