import Foundation

extension HarnessConfigDatabase {
  static let schema = [
    baseTablesSchema, sharedInstructionTrustSchema, fallbackTablesSchema, extensionTablesSchema,
  ].joined(separator: "\n")

  private static let baseTablesSchema = """
    CREATE TABLE global_instructions (
      singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
      content TEXT NOT NULL CHECK (length(content) > 0),
      updated_at INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE repository_instructions (
      repo_common_dir TEXT PRIMARY KEY CHECK (length(repo_common_dir) > 0),
      content TEXT NOT NULL CHECK (length(content) > 0),
      updated_at INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE workspace_instructions (
      workspace_id TEXT PRIMARY KEY CHECK (length(workspace_id) = 36),
      content TEXT NOT NULL CHECK (length(content) > 0),
      updated_at INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE global_shared_instruction_policies (
      file_name TEXT NOT NULL CHECK (file_name IN ('CLAUDE.md', 'AGENTS.md')),
      agent TEXT NOT NULL CHECK (agent IN ('claude', 'codex', 'agy')),
      mode TEXT NOT NULL CHECK (mode IN ('cli-native', 'orbe-append')),
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (file_name, agent)
    ) STRICT;

    CREATE TABLE repository_shared_instruction_policies (
      repo_scope_kind TEXT NOT NULL CHECK (repo_scope_kind IN ('git', 'directory')),
      repo_scope_path TEXT NOT NULL CHECK (length(repo_scope_path) > 0),
      file_name TEXT NOT NULL CHECK (file_name IN ('CLAUDE.md', 'AGENTS.md')),
      agent TEXT NOT NULL CHECK (agent IN ('claude', 'codex', 'agy')),
      mode TEXT NOT NULL CHECK (mode IN ('cli-native', 'orbe-append')),
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (repo_scope_kind, repo_scope_path, file_name, agent)
    ) STRICT;
    """

  /// v2 で加えたフォールバック優先順・直近手動選択・プール温存の 7 表（v1 からの移行でも同じ文で作る）。
  static let fallbackTablesSchema = """
    CREATE TABLE global_fallback_priority (
      singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
      entries_json TEXT NOT NULL CHECK (length(entries_json) > 0),
      updated_at INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE workspace_fallback_priorities (
      workspace_id TEXT PRIMARY KEY CHECK (length(workspace_id) = 36),
      entries_json TEXT NOT NULL CHECK (length(entries_json) > 0),
      updated_at INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE global_role_fallback_priorities (
      role_name TEXT PRIMARY KEY CHECK (length(role_name) > 0),
      entries_json TEXT NOT NULL CHECK (length(entries_json) > 0),
      updated_at INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE workspace_role_fallback_priorities (
      workspace_id TEXT NOT NULL CHECK (length(workspace_id) = 36),
      role_name TEXT NOT NULL CHECK (length(role_name) > 0),
      entries_json TEXT NOT NULL CHECK (length(entries_json) > 0),
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (workspace_id, role_name)
    ) STRICT;

    CREATE TABLE last_manual_selection (
      singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
      agent TEXT NOT NULL CHECK (agent IN ('claude', 'codex', 'agy')),
      updated_at INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE last_manual_cli_models (
      agent TEXT PRIMARY KEY CHECK (agent IN ('claude', 'codex', 'agy')),
      model TEXT NOT NULL CHECK (length(model) > 0),
      updated_at INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE reserved_quota_pools (
      agent TEXT NOT NULL CHECK (agent IN ('claude', 'codex', 'agy')),
      pool_id TEXT NOT NULL CHECK (length(pool_id) > 0),
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (agent, pool_id)
    ) STRICT;
    """

  /// チーム共有ファイル（`CLAUDE.md`／`AGENTS.md`）の生バイト SHA-256 信頼（v2 → v3 の移行でも同じ文で作る）。
  static let sharedInstructionTrustSchema = """
    CREATE TABLE shared_instruction_trust (
      repo_scope_kind TEXT NOT NULL CHECK (repo_scope_kind IN ('git', 'directory')),
      repo_scope_path TEXT NOT NULL CHECK (length(repo_scope_path) > 0),
      file_name TEXT NOT NULL CHECK (file_name IN ('CLAUDE.md', 'AGENTS.md')),
      digest_sha256 TEXT NOT NULL CHECK (length(digest_sha256) = 64),
      trusted_at INTEGER NOT NULL,
      PRIMARY KEY (repo_scope_kind, repo_scope_path, file_name)
    ) STRICT;
    """

  /// v3 で加えたリポジトリ単位の信頼とプラグイン有効／無効の 3 表（v2 からの移行でも同じ文で作る）。
  /// グローバルのプラグイン状態は既定が有効のため、無効化したプラグインだけを行として持つ。
  static let extensionTablesSchema = """
    CREATE TABLE trusted_repositories (
      repo_scope_kind TEXT NOT NULL CHECK (repo_scope_kind IN ('git', 'directory')),
      repo_scope_path TEXT NOT NULL CHECK (length(repo_scope_path) > 0),
      trusted_at INTEGER NOT NULL,
      PRIMARY KEY (repo_scope_kind, repo_scope_path)
    ) STRICT;

    CREATE TABLE global_disabled_plugins (
      plugin_name TEXT PRIMARY KEY CHECK (length(plugin_name) > 0),
      updated_at INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE workspace_plugin_states (
      workspace_id TEXT NOT NULL CHECK (length(workspace_id) = 36),
      plugin_name TEXT NOT NULL CHECK (length(plugin_name) > 0),
      enabled INTEGER NOT NULL CHECK (enabled IN (0, 1)),
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (workspace_id, plugin_name)
    ) STRICT;
    """
}
