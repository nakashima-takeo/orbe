import Foundation

extension HarnessConfigDatabase {
  static let schema = """
    CREATE TABLE repository_trust (
      repo_scope_kind TEXT NOT NULL CHECK (repo_scope_kind IN ('git', 'directory')),
      repo_scope_path TEXT NOT NULL CHECK (length(repo_scope_path) > 0),
      target_kind TEXT NOT NULL CHECK (target_kind IN ('skill', 'role')),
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
    """
}
