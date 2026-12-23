import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話 DB v4 の契約（v3 からの無損失な作り直し・役割なしの子・自動引き継ぎの無効化の保存・過去エントリの読み込み）を守る。
///
/// 壊れると何が起きるか: 既存会話 DB が退避されて履歴を失う、作り直した `sessions` の自己参照外部キーが消えた表を
/// 指したまま残り子の保存が壊れる、明示指定で起動した子が再開後に自動で引き継がれる、過去の会話を開けなくなる。
extension HarnessConversationStoreTests {
  /// v3 の会話 DB を開くと退避せず現行の版へ移行し、会話・セッション・エントリをそのまま復元する。作り直した
  /// `sessions` の自己参照外部キーは `sessions` を指し、移行後も子を保存できる。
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
      XCTAssertEqual(loaded.sessions.map(\.role), [nil, "worker"])
      XCTAssertEqual(loaded.sessions.map(\.roleSource), [nil, .repository])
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
    XCTAssertEqual(try raw.select("PRAGMA user_version;", []) { $0.int64(at: 0) }, [5])
    XCTAssertEqual(
      Set(try raw.select("PRAGMA foreign_key_list(sessions);", []) { $0.text(at: 2) ?? "" }),
      ["conversations", "sessions"])
  }

  /// 役割なしの子と、自動引き継ぎを無効にした子を保存・復元できる。役割と出所の片方だけの子、自動引き継ぎを
  /// 無効にした親は DB が拒否する。
  func testV4StoresRolelessChildAndAutoFallbackDisabled() throws {
    let store = openStore()
    defer { store.close() }
    let child = HarnessConversationStore.SessionSyncItem(
      id: "s2", seq: 2, kind: .codex, parentId: "s1", role: nil, roleSource: nil,
      model: "fake-large", agentSessionId: "agent-s2", autoFallbackDisabled: true, startSeq: 0,
      newEntries: [])
    let id = seedConversation(in: store, children: [child])

    let loaded = try store.loadConversation(id: id)
    XCTAssertEqual(loaded.sessions.map(\.role), [nil, nil])
    XCTAssertEqual(loaded.sessions.map(\.autoFallbackDisabled), [false, true])

    let raw = try rawDatabase()
    XCTAssertThrowsError(
      try raw.run(
        "UPDATE sessions SET role = 'worker' WHERE conversation_id = ? AND id = 's2';",
        [.text(id)]),
      "役割だけで出所の無い子は保存できない")
    XCTAssertThrowsError(
      try raw.run(
        "UPDATE sessions SET auto_fallback_disabled = 1 WHERE conversation_id = ? AND id = 's1';",
        [.text(id)]),
      "親は自動引き継ぎを無効にできない")
  }

  /// 全候補枯渇の詳細は、モデルを報告しない CLI の候補（CLI 標準のモデル）を含めて書き出し、そのまま読み戻せる。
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

  /// v3 の構成（`stashes` なし、`sessions` は役割必須の子・`auto_fallback_disabled` 列なし）へ戻し、版を 3 にする。
  private func downgradeToV3() throws {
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

  /// 子の起動記録は役割と出所を両方持つか両方持たず、自動引き継ぎの無効化は有効なときだけ書き出す。キーを持たない
  /// 既存の記録は自動引き継ぎ有効として読む。
  func testAgentStartedEntryCodesRolelessChildAndAutoFallbackDisabled() throws {
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    let pinned = HarnessEntry.agentStarted(
      .init(
        child: "s3", childKind: .codex, role: nil, roleSource: nil, skill: nil, group: nil,
        model: "gpt-5.4", assigned: true, autoFallbackDisabled: true))
    let pinnedData = try encoder.encode(pinned)
    let pinnedJSON = try XCTUnwrap(String(data: pinnedData, encoding: .utf8))
    XCTAssertFalse(pinnedJSON.contains("\"role"), pinnedJSON)
    XCTAssertTrue(pinnedJSON.contains("\"autoFallbackDisabled\":true"), pinnedJSON)
    XCTAssertEqual(try decoder.decode(HarnessEntry.self, from: pinnedData), pinned)

    let existing = """
      {"type":"agent-started","child":"s2","childKind":"claude","role":"worker",\
      "roleSource":"user","assigned":false}
      """
    XCTAssertEqual(
      try decoder.decode(HarnessEntry.self, from: Data(existing.utf8)),
      .agentStarted(
        .init(
          child: "s2", childKind: .claude, role: "worker", roleSource: .user, skill: nil,
          group: nil, model: nil, assigned: false)))

    for halfRole in [
      #"{"type":"agent-started","child":"s2","childKind":"claude","role":"worker","assigned":false}"#,
      #"{"type":"agent-started","child":"s2","childKind":"claude","roleSource":"user","assigned":false}"#,
    ] {
      XCTAssertThrowsError(try decoder.decode(HarnessEntry.self, from: Data(halfRole.utf8)))
    }
  }

  /// 過去の会話記録にある接続エントリの許可リスト（`allowedSkills`・`allowedRoles`）と拒否理由
  /// `role-skill-unavailable` を読み込みで失敗させず、許可リストは捨て、拒否理由はスキル利用不可として読む。
  func testLegacyConnectedAllowListsAndRoleSkillRejectReasonDecode() throws {
    let connected = HarnessEntry.connected(
      .init(
        resumed: false, agent: "fake", version: "0.1", role: "worker", roleSource: .user,
        systemPromptDelivery: .standard, tools: ["Skill", "Agent"], model: "fake-small"))
    let rejected = HarnessEntry.toolRejected(
      tool: "Agent", error: "不可", reason: .skillUnavailable)
    let id = UUID().uuidString
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: id, entries: [connected, rejected])
      store.close()
    }

    do {
      let raw = try rawDatabase()
      let payloads = try raw.select(
        "SELECT seq, payload_json FROM entries WHERE conversation_id = ? ORDER BY seq ASC",
        [.text(id)]
      ) { (Int($0.int64(at: 0)), $0.text(at: 1) ?? "") }
      XCTAssertEqual(payloads.count, 2)
      let legacyPatches: [[String: Any]] = [
        ["allowedSkills": ["s"], "allowedRoles": ["r"]],
        ["reason": "role-skill-unavailable"],
      ]
      for ((seq, json), patch) in zip(payloads, legacyPatches) {
        var object = try XCTUnwrap(
          try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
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
