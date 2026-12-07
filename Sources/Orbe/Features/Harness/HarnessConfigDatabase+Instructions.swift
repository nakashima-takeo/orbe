import Foundation

extension HarnessConfigDatabase {
  func upsertGlobalInstruction(_ content: String, updatedAt: Date) throws {
    try db.run(
      """
      INSERT INTO global_instructions (singleton, content, updated_at)
      VALUES (1, ?, ?)
      ON CONFLICT(singleton) DO UPDATE SET
        content = excluded.content,
        updated_at = excluded.updated_at
      """,
      [.text(content), .integer(HarnessConfigPersistence.millis(updatedAt))]
    )
  }

  func deleteGlobalInstruction() throws -> Bool {
    try db.run("DELETE FROM global_instructions WHERE singleton = 1", [])
    return try changesCount() > 0
  }

  func upsertRepositoryInstruction(
    _ content: String, commonDir: HarnessGitCommonDir, updatedAt: Date
  ) throws {
    try db.run(
      """
      INSERT INTO repository_instructions (repo_common_dir, content, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(repo_common_dir) DO UPDATE SET
        content = excluded.content,
        updated_at = excluded.updated_at
      """,
      [
        .text(commonDir.path),
        .text(content),
        .integer(HarnessConfigPersistence.millis(updatedAt)),
      ]
    )
  }

  func deleteRepositoryInstruction(commonDir: HarnessGitCommonDir) throws -> Bool {
    try db.run(
      "DELETE FROM repository_instructions WHERE repo_common_dir = ?",
      [.text(commonDir.path)]
    )
    return try changesCount() > 0
  }

  func upsertWorkspaceInstruction(_ content: String, workspaceId: UUID, updatedAt: Date) throws {
    try db.run(
      """
      INSERT INTO workspace_instructions (workspace_id, content, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(workspace_id) DO UPDATE SET
        content = excluded.content,
        updated_at = excluded.updated_at
      """,
      [
        .text(workspaceId.uuidString),
        .text(content),
        .integer(HarnessConfigPersistence.millis(updatedAt)),
      ]
    )
  }

  func deleteWorkspaceInstruction(workspaceId: UUID) throws -> Bool {
    try db.run(
      "DELETE FROM workspace_instructions WHERE workspace_id = ?",
      [.text(workspaceId.uuidString)]
    )
    return try changesCount() > 0
  }

  func upsertGlobalSharedPolicy(
    _ mode: HarnessSharedInstructionMode, key: HarnessSharedPolicyKey, updatedAt: Date
  ) throws {
    try db.run(
      """
      INSERT INTO global_shared_instruction_policies (file_name, agent, mode, updated_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(file_name, agent) DO UPDATE SET
        mode = excluded.mode,
        updated_at = excluded.updated_at
      """,
      [
        .text(key.file.rawValue),
        .text(key.agent.rawValue),
        .text(mode.rawValue),
        .integer(HarnessConfigPersistence.millis(updatedAt)),
      ]
    )
  }

  func deleteGlobalSharedPolicy(key: HarnessSharedPolicyKey) throws -> Bool {
    try db.run(
      "DELETE FROM global_shared_instruction_policies WHERE file_name = ? AND agent = ?",
      [.text(key.file.rawValue), .text(key.agent.rawValue)]
    )
    return try changesCount() > 0
  }

  func upsertRepositorySharedPolicy(
    _ mode: HarnessSharedInstructionMode,
    scope: HarnessRepositoryScope,
    key: HarnessSharedPolicyKey,
    updatedAt: Date
  ) throws {
    try db.run(
      """
      INSERT INTO repository_shared_instruction_policies (
        repo_scope_kind, repo_scope_path, file_name, agent, mode, updated_at
      )
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(repo_scope_kind, repo_scope_path, file_name, agent) DO UPDATE SET
        mode = excluded.mode,
        updated_at = excluded.updated_at
      """,
      [
        .text(scope.kind.rawValue),
        .text(scope.path),
        .text(key.file.rawValue),
        .text(key.agent.rawValue),
        .text(mode.rawValue),
        .integer(HarnessConfigPersistence.millis(updatedAt)),
      ]
    )
  }

  func deleteRepositorySharedPolicy(
    scope: HarnessRepositoryScope, key: HarnessSharedPolicyKey
  ) throws -> Bool {
    try db.run(
      """
      DELETE FROM repository_shared_instruction_policies
      WHERE repo_scope_kind = ? AND repo_scope_path = ? AND file_name = ? AND agent = ?
      """,
      [
        .text(scope.kind.rawValue),
        .text(scope.path),
        .text(key.file.rawValue),
        .text(key.agent.rawValue),
      ]
    )
    return try changesCount() > 0
  }

  func loadAndVerifyInstructions() throws -> HarnessConfigInstructionState {
    HarnessConfigInstructionState(
      globalInstruction: try loadAndVerifyGlobalInstruction(),
      repositoryInstructions: try loadAndVerifyRepositoryInstructions(),
      workspaceInstructions: try loadAndVerifyWorkspaceInstructions(),
      globalSharedPolicies: try loadAndVerifyGlobalSharedPolicies(),
      repositorySharedPolicies: try loadAndVerifyRepositorySharedPolicies()
    )
  }

  private func loadAndVerifyGlobalInstruction() throws -> String? {
    var result: String?
    _ = try db.select(
      "SELECT singleton, content, updated_at FROM global_instructions", []
    ) { statement in
      guard statement.optionalInt64(at: 0) == 1,
        let content = statement.text(at: 1),
        HarnessInstructionText.isValidStoredInstruction(content),
        statement.optionalInt64(at: 2) != nil
      else {
        throw Self.corrupt("invalid global_instructions row")
      }
      guard result == nil else {
        throw Self.corrupt("duplicate global_instructions row")
      }
      result = content
    }
    return result
  }

  private func loadAndVerifyRepositoryInstructions() throws -> [HarnessGitCommonDir: String] {
    var records: [HarnessGitCommonDir: String] = [:]
    _ = try db.select(
      "SELECT repo_common_dir, content, updated_at FROM repository_instructions", []
    ) { statement in
      guard let rawDir = statement.text(at: 0),
        let commonDir = HarnessGitCommonDir(rawDir),
        let content = statement.text(at: 1),
        HarnessInstructionText.isValidStoredInstruction(content),
        statement.optionalInt64(at: 2) != nil
      else {
        throw Self.corrupt("invalid repository_instructions row")
      }
      guard records[commonDir] == nil else {
        throw Self.corrupt("duplicate repository_instructions key")
      }
      records[commonDir] = content
    }
    return records
  }

  private func loadAndVerifyWorkspaceInstructions() throws -> [UUID: String] {
    var records: [UUID: String] = [:]
    _ = try db.select(
      "SELECT workspace_id, content, updated_at FROM workspace_instructions", []
    ) { statement in
      guard let workspaceId = HarnessConfigPersistence.decodeCanonicalUUID(statement.text(at: 0)),
        let content = statement.text(at: 1),
        HarnessInstructionText.isValidStoredInstruction(content),
        statement.optionalInt64(at: 2) != nil
      else {
        throw Self.corrupt("invalid workspace_instructions row")
      }
      guard records[workspaceId] == nil else {
        throw Self.corrupt("duplicate workspace_instructions key")
      }
      records[workspaceId] = content
    }
    return records
  }

  private func loadAndVerifyGlobalSharedPolicies() throws
    -> [HarnessSharedPolicyKey: HarnessSharedInstructionMode]
  {
    var policies: [HarnessSharedPolicyKey: HarnessSharedInstructionMode] = [:]
    _ = try db.select(
      "SELECT file_name, agent, mode, updated_at FROM global_shared_instruction_policies", []
    ) { statement in
      guard let fileRaw = statement.text(at: 0),
        let file = HarnessSharedInstructionFile(rawValue: fileRaw),
        let agentRaw = statement.text(at: 1),
        let agent = HarnessAgentKind(rawValue: agentRaw),
        let modeRaw = statement.text(at: 2),
        let mode = HarnessSharedInstructionMode(rawValue: modeRaw),
        statement.optionalInt64(at: 3) != nil
      else {
        throw Self.corrupt("invalid global_shared_instruction_policies row")
      }
      let key = HarnessSharedPolicyKey(file: file, agent: agent)
      guard policies[key] == nil else {
        throw Self.corrupt("duplicate global_shared_instruction_policies key")
      }
      policies[key] = mode
    }
    return policies
  }

  private func loadAndVerifyRepositorySharedPolicies() throws
    -> [HarnessRepositoryScope: [HarnessSharedPolicyKey: HarnessSharedInstructionMode]]
  {
    var policies: [HarnessRepositoryScope: [HarnessSharedPolicyKey: HarnessSharedInstructionMode]] =
      [:]
    _ = try db.select(
      """
      SELECT repo_scope_kind, repo_scope_path, file_name, agent, mode, updated_at
      FROM repository_shared_instruction_policies
      """,
      []
    ) { statement in
      guard let kindRaw = statement.text(at: 0),
        let scopeKind = HarnessRepositoryScopeKind(rawValue: kindRaw),
        let scopePath = statement.text(at: 1),
        let scope = HarnessRepositoryScope(kind: scopeKind, path: scopePath),
        let fileRaw = statement.text(at: 2),
        let file = HarnessSharedInstructionFile(rawValue: fileRaw),
        let agentRaw = statement.text(at: 3),
        let agent = HarnessAgentKind(rawValue: agentRaw),
        let modeRaw = statement.text(at: 4),
        let mode = HarnessSharedInstructionMode(rawValue: modeRaw),
        statement.optionalInt64(at: 5) != nil
      else {
        throw Self.corrupt("invalid repository_shared_instruction_policies row")
      }
      let key = HarnessSharedPolicyKey(file: file, agent: agent)
      guard policies[scope]?[key] == nil else {
        throw Self.corrupt("duplicate repository_shared_instruction_policies key")
      }
      policies[scope, default: [:]][key] = mode
    }
    return policies
  }
}
