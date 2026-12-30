import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  func testUpsertUpdatesKindForEverySession() throws {
    let store = openStore()
    defer { store.close() }
    let id = seedConversation(in: store, children: [makeChildItem(kind: .claude)])
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: id, cwd: "/repo/wt", workspaceId: Self.defaultWorkspaceId,
          workspaceRootPath: "/repo", title: "初回会話", createdAt: Self.baseTime,
          updatedAt: Self.baseTime.addingTimeInterval(10), clearClosure: false,
          sessions: [
            makeRootItem(
              kind: .codex, model: "fake-large", agentSessionId: "agent-codex", startSeq: 1,
              entries: [Self.parentHandoffEntry()]),
            makeChildItem(kind: .agy, model: "fake-small", agentSessionId: "agent-agy"),
          ])))

    let loaded = try store.loadConversation(id: id)
    XCTAssertEqual(loaded.sessions.map(\.kind), [.codex, .agy])
    XCTAssertEqual(loaded.sessions.map(\.model), ["fake-large", "fake-small"])
    XCTAssertEqual(loaded.sessions.map(\.agentSessionId), ["agent-codex", "agent-agy"])
    XCTAssertEqual(
      loaded.sessions.first?.entries, [.message(text: "hello"), Self.parentHandoffEntry()])
    XCTAssertEqual(try store.listConversations().first?.rootKind, .codex)
  }

  func testInconsistentParentHandoffPayloadCorruptsOnlyThatConversation() throws {
    let goodId = UUID().uuidString
    let badId = UUID().uuidString
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: goodId, entries: [Self.parentHandoffEntry()])
      _ = seedConversation(in: store, id: badId, entries: [Self.parentHandoffEntry()])
      store.close()
    }
    try rawDatabase().run(
      """
      UPDATE entries SET payload_json = json_set(payload_json, '$.totalChangedFileCount', 1)
      WHERE conversation_id = ?;
      """,
      [.text(badId)])

    let store = openStore()
    defer { store.close() }
    XCTAssertEqual(try quarantinedNames(), [], "個別会話の破損はフォルダ退避しない")
    XCTAssertEqual(
      try store.loadConversation(id: goodId).sessions.first?.entries, [Self.parentHandoffEntry()])
    XCTAssertThrowsError(try store.loadConversation(id: badId)) { error in
      XCTAssertEqual(error as? HarnessStoreError, .corruptConversation(badId))
    }
    XCTAssertTrue(store.isAvailable)
  }

  static func parentHandoffEntry() -> HarnessEntry {
    .parentHandoff(
      .init(
        fromKind: .claude, fromModel: "fake-small", toKind: .codex, toModel: nil,
        recentTurnCount: 6,
        changedFiles: [
          .init(path: "a.swift", addedLines: 3, removedLines: 1),
          .init(path: "b.swift", addedLines: nil, removedLines: nil),
        ],
        totalChangedFileCount: 40,
        resumableChildren: [.init(id: "s2", agent: "worker", kind: .agy, model: nil)],
        totalResumableChildCount: 17))
  }
}
