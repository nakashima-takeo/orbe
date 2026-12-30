import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  func testV8MigrationKeepsDraftsAndStoresEffort() throws {
    let id = UUID()
    let stash = [HarnessStashItem(seq: 3, text: "会話の Stash")]
    let homeStash = [HarnessStashItem(seq: 1, text: "Home の Stash")]
    let before: HarnessSavedConversation
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: id.uuidString, children: [makeChildItem()])
      store.saveStash(stash, scope: .conversation(id))
      before = try store.loadConversation(id: id.uuidString)
      store.close()
    }
    try replaceWithV5Database(thenMigrateTo: 8)
    do {
      let v8 = try HarnessConversationDatabase(rawDatabase())
      try v8.replaceStash(homeStash, scope: .home)
      try v8.upsertComposerDraft("会話の書きかけ", scope: .conversation(id))
      try v8.upsertComposerDraft("Home の書きかけ", scope: .home)
    }

    let efforts = [
      "fake-large": HarnessEffortCandidates(options: [], recommended: nil, isFetched: true)
    ]
    do {
      let migrated = openStore()
      defer { migrated.close() }
      XCTAssertEqual(try quarantinedNames(), [], "v8 からの移行で退避が発生しない")
      XCTAssertTrue(migrated.isAvailable, "移行後の形は新規作成の形と一致する")
      XCTAssertEqual(
        try migrated.requireDatabase().db.select("PRAGMA user_version", []) { $0.int(at: 0) }, [10])
      XCTAssertEqual(try migrated.loadConversation(id: id.uuidString), before)
      XCTAssertEqual(before.sessions.map(\.effort), [nil, nil])
      XCTAssertEqual(try migrated.loadStash(scope: .conversation(id)), stash)
      XCTAssertEqual(try migrated.loadStash(scope: .home), homeStash)
      XCTAssertEqual(try migrated.loadComposerDraft(scope: .conversation(id)), "会話の書きかけ")
      XCTAssertEqual(try migrated.loadComposerDraft(scope: .home), "Home の書きかけ")
      XCTAssertEqual(migrated.loadEffortCandidates(), [:])

      XCTAssertTrue(migrated.saveEffortCandidates(efforts, kind: .claude))
      XCTAssertTrue(
        migrated.syncConversation(
          .init(
            conversationId: id.uuidString, cwd: "/repo/wt", workspaceId: Self.defaultWorkspaceId,
            workspaceRootPath: "/repo", title: before.title, createdAt: Self.baseTime,
            updatedAt: Self.baseTime.addingTimeInterval(10), clearClosure: false,
            sessions: [
              .init(
                id: "s1", seq: 1, kind: .claude, parentId: nil, agent: nil, agentSource: nil,
                model: "fake-small", effort: "xhigh", agentSessionId: "agent-s1", startSeq: 1,
                newEntries: []),
              makeChildItem(startSeq: before.sessions[1].entries.count),
            ])))
    }

    let reopened = openStore()
    defer { reopened.close() }
    XCTAssertEqual(
      try reopened.loadConversation(id: id.uuidString).sessions.map(\.effort), ["xhigh", nil])
    XCTAssertEqual(reopened.loadEffortCandidates(), [.claude: efforts])
  }
}
