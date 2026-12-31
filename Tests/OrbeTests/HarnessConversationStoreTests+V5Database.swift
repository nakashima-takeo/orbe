import Foundation
import OrbeTestSupport
import XCTest

@testable import Orbe

extension HarnessConversationStoreTests {
  func replaceWithV5Database(thenMigrateTo version: Int32 = 5) throws {
    let file = try harnessConversationsFolder().appendingPathComponent("db.sqlite")
    let source = file.deletingLastPathComponent().appendingPathComponent("source.sqlite")
    try FileManager.default.moveItem(at: file, to: source)
    do {
      let raw = try rawDatabase()
      try raw.exec(Self.v5Schema)
      try raw.run("ATTACH DATABASE ? AS source", [.text(source.path)])
      for (table, columns) in Self.v5Columns {
        let sourceColumns =
          table == "sessions"
          ? columns.replacingOccurrences(of: "role", with: "agent") : columns
        try raw.exec(
          "INSERT INTO main.\(table) (\(columns)) SELECT \(sourceColumns) FROM source.\(table);")
      }
      try raw.exec("DETACH DATABASE source; PRAGMA foreign_keys = OFF;")
      try raw.transaction {
        for from in 5..<version {
          let migration = try XCTUnwrap(
            HarnessConversationPersistence.migrations.first { $0.from == from })
          try migration.run(raw)
        }
        try raw.exec("PRAGMA user_version = \(version);")
      }
    }
    try FileManager.default.removeItem(at: source)
  }

  private static let v5Columns = [
    (
      "conversations",
      """
      id, cwd, workspace_id, workspace_root_path, title, created_at, updated_at, closed_at,
      close_origin, closed_title, approval_policy
      """
    ),
    (
      "sessions",
      """
      conversation_id, id, seq, kind, parent_id, role, role_source, model, agent_session_id,
      auto_fallback_disabled
      """
    ),
    ("entries", "conversation_id, session_id, seq, entry_type, payload_json, created_at"),
    ("stashes", "conversation_id, seq, text"),
    ("input_history", "id, cwd, text, created_at"),
    ("model_caches", "kind, config_id, current_value, options_json, updated_at"),
  ]

  private static let v5Schema = """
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
      approval_policy TEXT NOT NULL DEFAULT 'auto'
        CHECK (approval_policy IN ('ask', 'auto', 'never')),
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
      ON conversations (closed_at DESC, updated_at DESC, id DESC)
      WHERE closed_at IS NOT NULL;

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
      auto_fallback_disabled INTEGER NOT NULL DEFAULT 0 CHECK (auto_fallback_disabled IN (0, 1)),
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
          AND (
            (role IS NULL AND role_source IS NULL)
            OR (role IS NOT NULL AND length(role) > 0 AND role_source IS NOT NULL)
          )
        )
      ),
      CHECK (parent_id IS NOT NULL OR auto_fallback_disabled = 0)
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

    CREATE TABLE stashes (
      conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
      seq INTEGER NOT NULL CHECK (seq >= 1),
      text TEXT NOT NULL CHECK (length(text) > 0),
      PRIMARY KEY (conversation_id, seq)
    );

    CREATE TABLE input_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      cwd TEXT NOT NULL,
      text TEXT NOT NULL,
      created_at INTEGER NOT NULL
    );

    CREATE INDEX idx_input_history_cwd_id
      ON input_history (cwd, id DESC);

    CREATE TABLE model_caches (
      kind TEXT PRIMARY KEY CHECK (kind IN ('claude', 'codex', 'agy')),
      config_id TEXT NOT NULL CHECK (length(config_id) > 0),
      current_value TEXT NOT NULL,
      options_json TEXT NOT NULL,
      updated_at INTEGER NOT NULL
    );
    """
}
