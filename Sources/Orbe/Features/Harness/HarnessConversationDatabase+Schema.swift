import Foundation

extension HarnessConversationDatabase {
  static let schema = """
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
      origin TEXT NOT NULL DEFAULT 'manual' CHECK (origin IN ('manual', 'job')),
      next_turn_kind TEXT CHECK (next_turn_kind IN ('claude', 'codex', 'agy')),
      next_turn_model TEXT CHECK (
        next_turn_model IS NULL OR (next_turn_kind IS NOT NULL AND length(next_turn_model) > 0)
      ),
      next_turn_effort TEXT CHECK (
        next_turn_effort IS NULL OR (next_turn_kind IS NOT NULL AND length(next_turn_effort) > 0)
      ),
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
      agent TEXT,
      agent_source TEXT CHECK (agent_source IN ('user', 'repository')),
      model TEXT,
      agent_session_id TEXT NOT NULL CHECK (length(agent_session_id) > 0),
      auto_fallback_disabled INTEGER NOT NULL DEFAULT 0 CHECK (auto_fallback_disabled IN (0, 1)),
      effort TEXT CHECK (effort IS NULL OR length(effort) > 0),
      PRIMARY KEY (conversation_id, id),
      UNIQUE (conversation_id, seq),
      FOREIGN KEY (conversation_id, parent_id)
        REFERENCES sessions(conversation_id, id) ON DELETE CASCADE,
      CHECK ((id = 's1') = (parent_id IS NULL)),
      CHECK (parent_id IS NULL OR parent_id <> id),
      CHECK (
        (agent IS NULL AND agent_source IS NULL)
        OR (agent IS NOT NULL AND length(agent) > 0 AND agent_source IS NOT NULL)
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

    CREATE TABLE stashes (
      conversation_id TEXT NOT NULL,
      seq INTEGER NOT NULL CHECK (seq >= 1),
      text TEXT NOT NULL CHECK (length(text) > 0),
      PRIMARY KEY (conversation_id, seq)
    );

    CREATE TABLE home_stashes (
      seq INTEGER NOT NULL PRIMARY KEY CHECK (seq >= 1),
      text TEXT NOT NULL CHECK (length(text) > 0)
    );

    CREATE TABLE composer_drafts (
      conversation_id TEXT PRIMARY KEY,
      text TEXT NOT NULL CHECK (length(text) > 0)
    );

    CREATE TABLE home_composer_draft (
      singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
      text TEXT NOT NULL CHECK (length(text) > 0)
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

    CREATE TABLE cli_commands (
      kind TEXT NOT NULL CHECK (kind IN ('claude', 'codex', 'agy')),
      cwd TEXT NOT NULL,
      commands_json TEXT NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (kind, cwd)
    );

    CREATE TABLE effort_candidates (
      kind TEXT NOT NULL CHECK (kind IN ('claude', 'codex', 'agy')),
      model TEXT NOT NULL CHECK (length(model) > 0),
      options_json TEXT NOT NULL,
      recommended TEXT,
      is_fetched INTEGER NOT NULL CHECK (is_fetched IN (0, 1)),
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (kind, model)
    );
    """
}
