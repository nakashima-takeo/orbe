import Foundation

extension HarnessConfigDatabase {
  static let schema = """
    CREATE TABLE repository_trust (
      repo_scope_kind TEXT NOT NULL CHECK (repo_scope_kind IN ('git', 'directory')),
      repo_scope_path TEXT NOT NULL CHECK (length(repo_scope_path) > 0),
      target_kind TEXT NOT NULL CHECK (target_kind IN ('skill', 'role', 'instruction_file')),
      target_name TEXT NOT NULL CHECK (length(target_name) > 0),
      digest_sha256 TEXT NOT NULL CHECK (length(digest_sha256) = 64),
      trusted_at INTEGER NOT NULL,
      PRIMARY KEY (repo_scope_kind, repo_scope_path, target_kind, target_name)
    ) STRICT;

    CREATE TABLE global_role_assignments (
      role_name TEXT PRIMARY KEY CHECK (length(role_name) > 0),
      agent TEXT NOT NULL CHECK (agent IN ('claude', 'codex', 'agy')),
      model TEXT CHECK (model IS NULL OR length(model) > 0),
      updated_at INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE workspace_role_assignments (
      workspace_id TEXT NOT NULL CHECK (length(workspace_id) = 36),
      role_name TEXT NOT NULL CHECK (length(role_name) > 0),
      agent TEXT NOT NULL CHECK (agent IN ('claude', 'codex', 'agy')),
      model TEXT CHECK (model IS NULL OR length(model) > 0),
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (workspace_id, role_name)
    ) STRICT;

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
}
