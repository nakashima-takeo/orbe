import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  func testV9MigrationPreservesAgentIdentityAcrossLaunchConnectionAndHandoff() throws {
    let store = openStore()
    let id = seedConversation(in: store, entries: [], children: [makeChildItem()])
    store.close()
    try replaceWithV5Database(thenMigrateTo: 9)
    try rawDatabase().run(
      """
      INSERT INTO entries (conversation_id, session_id, seq, entry_type, payload_json, created_at)
      VALUES
        (?1, 's1', 0, 'agent-started',
          '{"type":"agent-started","child":"s2","childKind":"codex",
            "role":"worker","roleSource":"repository","assigned":true}', 0),
        (?1, 's2', 0, 'connected',
          '{"type":"connected","resumed":false,"agent":"codex-acp","version":"0.1",
            "role":"worker","roleSource":"repository","systemPromptDelivery":"standard",
            "tools":["Skill","Agent"],"model":"fake-large"}', 0),
        (?1, 's1', 1, 'parent-handoff',
          '{"type":"parent-handoff","fromKind":"claude","toKind":"codex","recentTurnCount":1,
            "changedFiles":[],"totalChangedFileCount":0,"totalResumableChildCount":1,
            "resumableChildren":[{"id":"s2","kind":"codex","role":"worker"}]}', 0),
        (?1, 's1', 2, 'tool-rejected',
          '{"type":"tool-rejected","tool":"Agent","error":"不可","reason":"role-unavailable"}', 0),
        (?1, 's1', 3, 'tool-rejected',
          '{"type":"tool-rejected","tool":"Agent","error":"不可","reason":"role-skill-unavailable"}', 0)
      """, [.text(id)])
    try rawDatabase().exec("UPDATE sessions SET effort = 'high' WHERE id = 's2'")

    let migrated = openStore()
    defer { migrated.close() }
    let sessions = try migrated.loadConversation(id: id).sessions
    XCTAssertEqual(sessions.map(\.effort), [nil, "high"])
    XCTAssertEqual(
      sessions.first?.entries,
      [
        .agentStarted(
          .init(
            child: "s2", childKind: .codex, agent: "worker", agentSource: .repository,
            skill: nil, group: nil, model: nil, assigned: true)),
        .parentHandoff(
          .init(
            fromKind: .claude, fromModel: nil, toKind: .codex, toModel: nil, recentTurnCount: 1,
            changedFiles: [], totalChangedFileCount: 0,
            resumableChildren: [.init(id: "s2", agent: "worker", kind: .codex, model: nil)],
            totalResumableChildCount: 1)),
        .toolRejected(tool: "Agent", error: "不可", reason: .agentUnavailable),
        .toolRejected(tool: "Agent", error: "不可", reason: .skillUnavailable),
      ])
    XCTAssertEqual(
      sessions.last?.entries,
      [
        .connected(
          .init(
            resumed: false, acpAgent: "codex-acp", version: "0.1", agent: "worker",
            agentSource: .repository, systemPromptDelivery: .standard, tools: ["Skill", "Agent"],
            model: "fake-large"))
      ])
  }

  func testV9MigrationPreservesUnreadablePayloadsAndOnlyIsolatesTheirConversations() throws {
    let store = openStore()
    let good = seedConversation(in: store)
    let broken = [
      seedConversation(in: store): "{",
      seedConversation(in: store):
        #"{"type":"connected","resumed":true,"agent":"acp","version":"1","tools":[-1e400]}"#,
    ]
    store.close()
    try replaceWithV5Database(thenMigrateTo: 9)
    try rawDatabase().exec(
      """
      UPDATE entries SET entry_type = 'connected', payload_json =
        '{"type":"connected","resumed":true,"agent":"acp","version":"1",
          "systemPromptDelivery":"standard","tools":[]}'
      """)
    for (id, payload) in broken {
      try rawDatabase().run(
        "UPDATE entries SET payload_json = ? WHERE conversation_id = ?",
        [.text(payload), .text(id)]
      )
    }

    let migrated = openStore()
    defer { migrated.close() }
    let db = try migrated.requireDatabase().db
    for (id, payload) in broken {
      XCTAssertThrowsError(try migrated.loadConversation(id: id)) { error in
        XCTAssertEqual(error as? HarnessStoreError, .corruptConversation(id))
      }
      let payloads = try db.select(
        "SELECT payload_json FROM entries WHERE conversation_id = ?", [.text(id)]
      ) { $0.text(at: 0) }
      XCTAssertEqual(payloads, [payload])
    }
    XCTAssertEqual(
      try migrated.loadConversation(id: good).sessions.first?.entries,
      [
        .connected(
          .init(
            resumed: true, acpAgent: "acp", version: "1", agent: nil, agentSource: nil,
            systemPromptDelivery: .standard, tools: [], model: nil))
      ])
  }
}
