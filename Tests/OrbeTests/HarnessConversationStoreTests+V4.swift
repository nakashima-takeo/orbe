import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  func testV2MigrationPreservesConversation() throws {
    let store = openStore()
    let id = seedConversation(in: store, approvalPolicy: .ask)
    let before = try store.loadConversation(id: id)
    store.close()
    try downgradeToV3()
    try rawDatabase().exec("PRAGMA user_version = 2;")

    let migrated = openStore()
    defer { migrated.close() }
    XCTAssertEqual(try migrated.loadConversation(id: id), before)
    XCTAssertEqual(try quarantinedNames(), [])
  }

  func testV3MigrationRebuildsSessionsWithoutLoss() throws {
    let id = UUID().uuidString
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: id, title: "v3既存会話", children: [makeChildItem()])
      store.close()
    }
    try downgradeToV3()

    do {
      let store = openStore()
      defer { store.close() }
      XCTAssertEqual(try quarantinedNames(), [], "v3 からの移行で退避が発生しない")
      let loaded = try store.loadConversation(id: id)
      XCTAssertEqual(loaded.title, "v3既存会話")
      XCTAssertEqual(loaded.sessions.map(\.kind), [.claude, .codex])
      XCTAssertEqual(loaded.sessions.map(\.agent), [nil, "worker"])
      XCTAssertEqual(loaded.sessions.map(\.agentSource), [nil, .repository])
      XCTAssertEqual(loaded.sessions.map(\.autoFallbackDisabled), [false, false])
      XCTAssertEqual(loaded.sessions.first?.entries, [.message(text: "hello")])
      XCTAssertTrue(
        store.syncConversation(
          .init(
            conversationId: id, cwd: "/repo/wt", workspaceId: Self.defaultWorkspaceId,
            workspaceRootPath: "/repo", title: "v3既存会話", createdAt: Self.baseTime,
            updatedAt: Self.baseTime.addingTimeInterval(10), clearClosure: false,
            sessions: [
              makeRootItem(startSeq: 1),
              makeChildItem(startSeq: 0),
              makeChildItem(id: "s3", seq: 3, parentId: "s2", agentSessionId: "agent-s3"),
            ])),
        "移行後も孫セッションを保存できる")
    }
    let raw = try rawDatabase()
    XCTAssertEqual(try raw.select("PRAGMA user_version;", []) { $0.int64(at: 0) }, [9])
    XCTAssertEqual(
      Set(try raw.select("PRAGMA foreign_key_list(sessions);", []) { $0.text(at: 2) ?? "" }),
      ["conversations", "sessions"])
  }

  func testV4StoresAgentlessChildAndAutoFallbackDisabled() throws {
    let store = openStore()
    defer { store.close() }
    let child = HarnessConversationStore.SessionSyncItem(
      id: "s2", seq: 2, kind: .codex, parentId: "s1", agent: nil, agentSource: nil,
      model: "fake-large", agentSessionId: "agent-s2", autoFallbackDisabled: true, startSeq: 0,
      newEntries: [])
    let id = seedConversation(in: store, children: [child])

    let loaded = try store.loadConversation(id: id)
    XCTAssertEqual(loaded.sessions.map(\.agent), [nil, nil])
    XCTAssertEqual(loaded.sessions.map(\.autoFallbackDisabled), [false, true])

    let raw = try rawDatabase()
    for sessionId in ["s1", "s2"] {
      XCTAssertThrowsError(
        try raw.run(
          "UPDATE sessions SET agent = 'worker' WHERE conversation_id = ? AND id = ?;",
          [.text(id), .text(sessionId)]),
        "エージェントだけで所属層の無いセッションは保存できない: \(sessionId)")
    }
  }

  func testFallbackExhaustedWithDefaultModelCandidateRoundTrips() throws {
    let store = openStore()
    defer { store.close() }
    let detail = HarnessFallbackExhaustedDetail(candidates: [
      .init(kind: .codex, model: nil, reason: .quotaExhausted(poolLabel: "5h", resetAtMs: 1_000)),
      .init(kind: .claude, model: "fake-small", reason: .adapterUnavailable),
    ])
    let entries: [HarnessEntry] = [
      .fallbackExhausted(.init(mode: .stopped, detail: detail)),
      .outcome(.failed(reason: "停止", waits: [], fallbackExhausted: detail)),
    ]
    let id = seedConversation(in: store, entries: entries)

    XCTAssertEqual(try store.loadConversation(id: id).sessions.first?.entries, entries)
    XCTAssertEqual(detail.earliestRecoveryAtMs, 1_000)
  }

  private func downgradeToV3() throws {
    try replaceWithV5Database()
    let raw = try rawDatabase()
    try raw.exec(
      """
      PRAGMA foreign_keys = OFF;
      BEGIN;
      DROP TABLE stashes;
      CREATE TABLE sessions_v3 (
        conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
        id TEXT NOT NULL CHECK (length(id) > 0),
        seq INTEGER NOT NULL CHECK (seq >= 1),
        kind TEXT NOT NULL CHECK (kind IN ('claude', 'codex', 'agy')),
        parent_id TEXT,
        role TEXT,
        role_source TEXT CHECK (role_source IN ('user', 'repository')),
        model TEXT,
        agent_session_id TEXT NOT NULL CHECK (length(agent_session_id) > 0),
        PRIMARY KEY (conversation_id, id),
        UNIQUE (conversation_id, seq),
        FOREIGN KEY (conversation_id, parent_id)
          REFERENCES sessions(conversation_id, id) ON DELETE CASCADE,
        CHECK ((id = 's1') = (parent_id IS NULL)),
        CHECK (parent_id IS NULL OR parent_id <> id),
        CHECK (
          (parent_id IS NULL AND role IS NULL AND role_source IS NULL)
          OR (
            parent_id IS NOT NULL
            AND role IS NOT NULL
            AND length(role) > 0
            AND role_source IS NOT NULL
          )
        )
      );
      INSERT INTO sessions_v3
      SELECT conversation_id, id, seq, kind, parent_id, role, role_source, model, agent_session_id
      FROM sessions;
      DROP TABLE sessions;
      ALTER TABLE sessions_v3 RENAME TO sessions;
      COMMIT;
      PRAGMA foreign_keys = ON;
      PRAGMA user_version = 3;
      """)
  }

  func testAgentStartedEntryCodesAgentlessChildAndLaunchFlags() throws {
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    let pinned = HarnessEntry.agentStarted(
      .init(
        child: "s3", childKind: .codex, agent: nil, agentSource: nil, skill: nil, group: nil,
        model: "gpt-5.4", assigned: true, autoFallbackDisabled: true))
    let pinnedData = try encoder.encode(pinned)
    let pinnedJSON = try XCTUnwrap(String(data: pinnedData, encoding: .utf8))
    XCTAssertFalse(pinnedJSON.contains("\"agent\""), pinnedJSON)
    XCTAssertTrue(pinnedJSON.contains("\"autoFallbackDisabled\":true"), pinnedJSON)
    XCTAssertFalse(pinnedJSON.contains("explicitlySpecified"), pinnedJSON)
    XCTAssertEqual(try decoder.decode(HarnessEntry.self, from: pinnedData), pinned)

    let specified = HarnessEntry.agentStarted(
      .init(
        child: "s3", childKind: .codex, agent: nil, agentSource: nil, skill: nil, group: nil,
        model: "gpt-5.4", assigned: true, explicitlySpecified: true))
    let specifiedData = try encoder.encode(specified)
    let specifiedJSON = try XCTUnwrap(String(data: specifiedData, encoding: .utf8))
    XCTAssertTrue(specifiedJSON.contains("\"explicitlySpecified\":true"), specifiedJSON)
    XCTAssertEqual(try decoder.decode(HarnessEntry.self, from: specifiedData), specified)

    let existing = """
      {"type":"agent-started","child":"s2","childKind":"claude","agent":"worker",\
      "agentSource":"user","assigned":false}
      """
    XCTAssertEqual(
      try decoder.decode(HarnessEntry.self, from: Data(existing.utf8)),
      .agentStarted(
        .init(
          child: "s2", childKind: .claude, agent: "worker", agentSource: .user, skill: nil,
          group: nil, model: nil, assigned: false)))

    for halfAgent in [
      #"{"type":"agent-started","child":"s2","childKind":"claude","agent":"worker","assigned":false}"#,
      #"{"type":"agent-started","child":"s2","childKind":"claude","agentSource":"user","assigned":false}"#,
    ] {
      XCTAssertThrowsError(try decoder.decode(HarnessEntry.self, from: Data(halfAgent.utf8)))
    }
  }

  func testV8MigrationPreservesConnectedAgentAndNormalizesRejectReason() throws {
    let connected = HarnessEntry.connected(
      .init(
        resumed: false, acpAgent: "fake", version: "0.1", agent: "worker", agentSource: .user,
        systemPromptDelivery: .standard, tools: ["Skill", "Agent"], model: "fake-small"))
    let rejected = HarnessEntry.toolRejected(
      tool: "Agent", error: "不可", reason: .skillUnavailable)
    let id = UUID().uuidString
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: id, entries: [connected, rejected])
      store.close()
    }

    try replaceWithV5Database(thenMigrateTo: 8)
    do {
      let raw = try rawDatabase()
      let payloads = try raw.select(
        "SELECT seq, payload_json FROM entries WHERE conversation_id = ? ORDER BY seq ASC",
        [.text(id)]
      ) { (Int($0.int64(at: 0)), $0.text(at: 1) ?? "") }
      XCTAssertEqual(payloads.count, 2)
      let legacyPatches: [[String: Any]] = [
        ["agent": "fake", "role": "worker", "roleSource": "user"],
        ["reason": "role-skill-unavailable"],
      ]
      for ((seq, json), patch) in zip(payloads, legacyPatches) {
        var object = try XCTUnwrap(
          try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        object.removeValue(forKey: "acpAgent")
        object.removeValue(forKey: "agentSource")
        object.merge(patch) { _, legacy in legacy }
        let legacy = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        try raw.run(
          "UPDATE entries SET payload_json = ? WHERE conversation_id = ? AND seq = ?",
          [
            .text(try XCTUnwrap(String(bytes: legacy, encoding: .utf8))), .text(id),
            .integer(Int64(seq)),
          ])
      }
    }

    let reopened = openStore()
    defer { reopened.close() }
    XCTAssertEqual(
      try reopened.loadConversation(id: id).sessions.first?.entries, [connected, rejected])
  }
}
