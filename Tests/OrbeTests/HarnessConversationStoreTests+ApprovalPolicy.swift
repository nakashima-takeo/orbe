import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

/// 会話 DB の v1 からの連鎖移行（v2 での既存会話への `approval_policy = 'auto'` 付与を含む無損失移行）・
/// `approval_policy` の保存／UPSERT 更新／復元・起動時検証での不正値退避・
/// `HarnessApprovalPolicyEntry.appliesOnNextTurn` の Codable 後方互換と DB 往復を守る。
extension HarnessConversationStoreTests {
  /// v1 スキーマの既存会話 DB を現行版で開くと退避せず連鎖移行されて `approvalPolicy == .auto` で復元され、
  /// UPSERT によるポリシー更新と新規 `.ask` 会話の保存・復元が成り立つ。
  func testV1MigrationChainPreservesDataDefaultsToAutoAndUpsertUpdatesPolicy() throws {
    let v1Id = UUID().uuidString
    try seedV1Database(conversationId: v1Id)

    let store = openStore()
    XCTAssertEqual(try quarantinedNames(), [], "v1 からの連鎖移行で退避が発生しない")

    let migrated = try store.loadConversation(id: v1Id)
    XCTAssertEqual(migrated.title, "v1既存会話")
    XCTAssertEqual(migrated.approvalPolicy, .auto, "v1 からの既存会話には既定 auto が付与される")
    XCTAssertEqual(migrated.sessions.first?.entries, [.message(text: "from-v1")])

    // UPSERT で approval_policy を .never へ更新し、新規会話は .ask で保存する。
    let askId = seedConversation(in: store, title: "確認あり会話", approvalPolicy: .ask)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: v1Id, cwd: "/repo/v1", workspaceId: Self.defaultWorkspaceId,
          workspaceRootPath: "/repo", title: "v1既存会話",
          createdAt: Self.baseTime, updatedAt: Self.baseTime.addingTimeInterval(60),
          clearClosure: false, approvalPolicy: .never,
          sessions: [makeRootItem(startSeq: 1, entries: [.message(text: "v2")])]
        )))
    store.close()

    let reopened = openStore()
    defer { reopened.close() }
    let updatedV1 = try reopened.loadConversation(id: v1Id)
    XCTAssertEqual(updatedV1.approvalPolicy, .never, "UPSERT の approval_policy 更新が再起動後も保たれる")
    XCTAssertEqual(
      updatedV1.sessions.first?.entries, [.message(text: "from-v1"), .message(text: "v2")])
    XCTAssertEqual(try reopened.loadConversation(id: askId).approvalPolicy, .ask)
  }

  /// `conversations.approval_policy` に許容外値が書き込まれた DB を再オープンすると、
  /// 起動時検査（`verifyConversations`）が Tier 1 破損として退避＋新規作成する。
  func testStartupVerifyQuarantinesInvalidApprovalPolicy() throws {
    let id = UUID().uuidString
    do {
      let store = openStore()
      _ = seedConversation(in: store, id: id, approvalPolicy: .ask)
      store.close()
    }
    do {
      let raw = try rawDatabase()
      try raw.exec("PRAGMA ignore_check_constraints = ON;")
      try raw.run("UPDATE conversations SET approval_policy = 'none' WHERE id = ?;", [.text(id)])
      try raw.exec("PRAGMA ignore_check_constraints = OFF;")
    }

    let reopened = openStore()
    defer { reopened.close() }
    XCTAssertEqual(try quarantinedNames().count, 1, "起動時検査で不正 approval_policy の DB が退避される")
    XCTAssertEqual(try reopened.listConversations(), [])
  }

  /// `appliesOnNextTurn` は `true` のみ JSON へ出力され、`false` はキー省略でエンコードされる。
  /// キーを持たない旧 JSON でも後方互換で `appliesOnNextTurn == false` に復号でき、DB 往復も保たれる。
  func testApprovalPolicyEntryAppliesOnNextTurnCodableBackwardCompatibility() throws {
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()

    let nextTurnEntry = HarnessEntry.approvalPolicy(
      .init(
        result: .switched, policy: .ask, requestedMode: "workspace-write",
        appliedMode: "workspace-write", error: nil, appliesOnNextTurn: true))
    let immediateEntry = HarnessEntry.approvalPolicy(
      .init(
        result: .switched, policy: .ask, requestedMode: "default",
        appliedMode: "default", error: nil, appliesOnNextTurn: false))

    let nextTurnData = try encoder.encode(nextTurnEntry)
    let nextTurnJSON = try XCTUnwrap(String(data: nextTurnData, encoding: .utf8))
    XCTAssertTrue(nextTurnJSON.contains("\"appliesOnNextTurn\":true"))
    XCTAssertEqual(try decoder.decode(HarnessEntry.self, from: nextTurnData), nextTurnEntry)

    let immediateData = try encoder.encode(immediateEntry)
    let immediateJSON = try XCTUnwrap(String(data: immediateData, encoding: .utf8))
    XCTAssertFalse(immediateJSON.contains("appliesOnNextTurn"), "false は旧形式互換のため省略する")
    XCTAssertEqual(try decoder.decode(HarnessEntry.self, from: immediateData), immediateEntry)

    // appliesOnNextTurn キーを持たない旧 JSON も後方互換で false として復号できる。
    let legacyJSON = """
      {"type":"approval-policy","result":"switched","policy":"ask","requestedMode":"default","appliedMode":"default"}
      """
    XCTAssertEqual(
      try decoder.decode(HarnessEntry.self, from: Data(legacyJSON.utf8)), immediateEntry)

    // DB 経由でも appliesOnNextTurn: true / false の双方がそのまま往復する。
    let store = openStore()
    defer { store.close() }
    let convId = seedConversation(in: store, title: "次ターン互換", approvalPolicy: .ask)
    XCTAssertTrue(
      store.syncConversation(
        .init(
          conversationId: convId, cwd: "/repo", workspaceId: Self.defaultWorkspaceId,
          workspaceRootPath: "/repo", title: "次ターン互換",
          createdAt: Self.baseTime, updatedAt: Self.baseTime.addingTimeInterval(10),
          clearClosure: false, approvalPolicy: .ask,
          sessions: [makeRootItem(startSeq: 1, entries: [nextTurnEntry, immediateEntry])]
        )))
    let loaded = try store.loadConversation(id: convId)
    XCTAssertEqual(
      loaded.sessions.first?.entries, [.message(text: "hello"), nextTurnEntry, immediateEntry])
  }

  // MARK: - Helpers

  private func seedV1Database(conversationId: String) throws {
    let folder = try harnessConversationsFolder()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let db = try SQLiteDatabase(url: folder.appendingPathComponent("db.sqlite"))
    try db.exec(Self.v1Schema)
    try db.exec("PRAGMA user_version = 1;")
    let ts = HarnessConversationPersistence.millis(Self.baseTime)
    try db.run(
      """
      INSERT INTO conversations (id, cwd, workspace_id, workspace_root_path, title, created_at, updated_at)
      VALUES (?, ?, ?, ?, ?, ?, ?);
      """,
      [
        .text(conversationId), .text("/repo/v1"), .text(Self.defaultWorkspaceId.uuidString),
        .text("/repo"), .text("v1既存会話"), .integer(ts), .integer(ts),
      ])
    try db.run(
      """
      INSERT INTO sessions (conversation_id, id, seq, kind, parent_id, role, role_source, model, agent_session_id)
      VALUES (?, 's1', 1, 'claude', NULL, NULL, NULL, 'fake-small', 'agent-v1');
      """,
      [.text(conversationId)])
    let payload = try XCTUnwrap(
      String(data: try JSONEncoder().encode(HarnessEntry.message(text: "from-v1")), encoding: .utf8)
    )
    try db.run(
      """
      INSERT INTO entries (conversation_id, session_id, seq, entry_type, payload_json, created_at)
      VALUES (?, 's1', 0, 'message', ?, ?);
      """,
      [.text(conversationId), .text(payload), .integer(ts)])
  }

  private static let v1Schema = """
    CREATE TABLE conversations (
      id TEXT PRIMARY KEY,
      cwd TEXT NOT NULL,
      workspace_id TEXT NOT NULL,
      workspace_root_path TEXT NOT NULL CHECK (length(workspace_root_path) > 0),
      title TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      closed_at INTEGER,
      close_origin TEXT CHECK (
        close_origin IN ('agent', 'gesture', 'process', 'controlAPI', 'unresolved')
      ),
      closed_title TEXT,
      CHECK (
        (closed_at IS NULL AND close_origin IS NULL AND closed_title IS NULL)
        OR (
          closed_at IS NOT NULL
          AND close_origin IS NOT NULL
          AND (closed_title IS NULL OR length(closed_title) > 0)
        )
      )
    );
    CREATE INDEX idx_conversations_closed
      ON conversations (closed_at DESC, updated_at DESC, id DESC) WHERE closed_at IS NOT NULL;
    CREATE INDEX idx_conversations_workspace_id_closed
      ON conversations (workspace_id, closed_at DESC, updated_at DESC, id DESC)
      WHERE closed_at IS NOT NULL;
    CREATE INDEX idx_conversations_workspace_closed
      ON conversations (workspace_root_path, closed_at DESC, updated_at DESC, id DESC)
      WHERE closed_at IS NOT NULL;
    CREATE INDEX idx_conversations_cwd_updated
      ON conversations (cwd, updated_at DESC, id DESC);
    CREATE TABLE sessions (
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
          parent_id IS NOT NULL AND role IS NOT NULL AND length(role) > 0 AND role_source IS NOT NULL
        )
      )
    );
    CREATE TABLE entries (
      conversation_id TEXT NOT NULL,
      session_id TEXT NOT NULL,
      seq INTEGER NOT NULL CHECK (seq >= 0),
      entry_type TEXT NOT NULL CHECK (length(entry_type) > 0),
      payload_json TEXT NOT NULL,
      created_at INTEGER NOT NULL,
      PRIMARY KEY (conversation_id, session_id, seq),
      FOREIGN KEY (conversation_id, session_id)
        REFERENCES sessions(conversation_id, id) ON DELETE CASCADE
    );
    CREATE TABLE input_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      cwd TEXT NOT NULL,
      text TEXT NOT NULL,
      created_at INTEGER NOT NULL
    );
    CREATE INDEX idx_input_history_cwd_id ON input_history (cwd, id DESC);
    CREATE TABLE model_caches (
      kind TEXT PRIMARY KEY CHECK (kind IN ('claude', 'codex', 'agy')),
      config_id TEXT NOT NULL CHECK (length(config_id) > 0),
      current_value TEXT NOT NULL,
      options_json TEXT NOT NULL,
      updated_at INTEGER NOT NULL
    );
    """
}
