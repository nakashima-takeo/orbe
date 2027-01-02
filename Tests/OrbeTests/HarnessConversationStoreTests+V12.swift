import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  func testV12MigrationAddsAnEmptyNextTurnModelThatRoundTrips() throws {
    let store = openStore()
    let id = seedConversation(in: store)
    let before = try store.loadConversation(id: id)
    store.close()
    try replaceWithV5Database(thenMigrateTo: 11)

    let migrated = openStore()
    defer { migrated.close() }
    XCTAssertTrue(migrated.isAvailable, "移行後の形は新規作成の形と一致する")
    XCTAssertEqual(try quarantinedNames(), [])
    XCTAssertEqual(try migrated.loadConversation(id: id), before)
    XCTAssertNil(before.nextTurnModel)

    for next in [
      HarnessNextTurnModel(
        selection: .init(kind: .codex, model: .explicit("fake-large")), effort: "high"),
      HarnessNextTurnModel(selection: .init(kind: .agy, model: .cliDefault)),
      nil,
    ] {
      XCTAssertTrue(
        migrated.syncConversation(
          .init(
            conversationId: id, cwd: "/repo/wt", workspaceId: Self.defaultWorkspaceId,
            workspaceRootPath: "/repo", title: "初回会話", createdAt: Self.baseTime,
            updatedAt: Self.baseTime, clearClosure: false, nextTurnModel: next,
            sessions: [makeRootItem(startSeq: 1)])))
      XCTAssertEqual(try migrated.loadConversation(id: id).nextTurnModel, next)
    }
    for column in ["next_turn_model", "next_turn_effort"] {
      XCTAssertThrowsError(
        try rawDatabase().exec("UPDATE conversations SET \(column) = 'x'"), "CLI の無い \(column)")
    }
  }
}
