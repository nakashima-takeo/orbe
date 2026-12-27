import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  func testV8MigrationPreservesAgentIdentityAcrossLaunchConnectionAndHandoff() throws {
    let store = openStore()
    let id = seedConversation(in: store, entries: [], children: [makeChildItem()])
    store.close()
    try replaceWithV5Database(thenMigrateTo: 8)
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

    let migrated = openStore()
    defer { migrated.close() }
    let sessions = try migrated.loadConversation(id: id).sessions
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

  func testV8MigrationPreservesUnreadablePayloadAndOnlyIsolatesItsConversation() throws {
    let store = openStore()
    let bad = seedConversation(in: store)
    let good = seedConversation(in: store)
    store.close()
    try replaceWithV5Database(thenMigrateTo: 8)
    try rawDatabase().run(
      """
      UPDATE entries SET entry_type = 'connected', payload_json =
        CASE WHEN conversation_id = ? THEN '{' ELSE
          '{"type":"connected","resumed":true,"agent":"acp","version":"1",
            "systemPromptDelivery":"standard","tools":[]}' END
      """, [.text(bad)])

    let migrated = openStore()
    defer { migrated.close() }
    XCTAssertThrowsError(try migrated.loadConversation(id: bad)) { error in
      XCTAssertEqual(error as? HarnessStoreError, .corruptConversation(bad))
    }
    XCTAssertEqual(
      try migrated.loadConversation(id: good).sessions.first?.entries,
      [
        .connected(
          .init(
            resumed: true, acpAgent: "acp", version: "1", agent: nil, agentSource: nil,
            systemPromptDelivery: .standard, tools: [], model: nil))
      ])
    let db = try migrated.requireDatabase().db
    let payloads = try db.select(
      "SELECT payload_json FROM entries WHERE conversation_id = ?", [.text(bad)]
    ) { $0.text(at: 0) }
    XCTAssertEqual(payloads, ["{"])
  }
}
