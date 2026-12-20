import Foundation

/// リポジトリ信頼・プラグイン有効／無効の SQL と起動時全行検証。
extension HarnessConfigDatabase {
  func upsertTrustedRepository(_ repository: HarnessTrustedRepository) throws {
    try db.run(
      """
      INSERT INTO trusted_repositories (repo_scope_kind, repo_scope_path, trusted_at)
      VALUES (?, ?, ?)
      ON CONFLICT(repo_scope_kind, repo_scope_path) DO UPDATE SET
        trusted_at = excluded.trusted_at
      """,
      [
        .text(repository.scope.kind.rawValue), .text(repository.scope.path),
        .integer(HarnessConfigPersistence.millis(repository.trustedAt)),
      ]
    )
  }

  func deleteTrustedRepository(scope: HarnessRepositoryScope) throws -> Bool {
    try db.run(
      "DELETE FROM trusted_repositories WHERE repo_scope_kind = ? AND repo_scope_path = ?",
      [.text(scope.kind.rawValue), .text(scope.path)])
    return try changesCount() > 0
  }

  func upsertGlobalDisabledPlugin(_ pluginName: String, updatedAt: Date) throws {
    try db.run(
      """
      INSERT INTO global_disabled_plugins (plugin_name, updated_at)
      VALUES (?, ?)
      ON CONFLICT(plugin_name) DO UPDATE SET updated_at = excluded.updated_at
      """,
      [.text(pluginName), .integer(HarnessConfigPersistence.millis(updatedAt))]
    )
  }

  func deleteGlobalDisabledPlugin(_ pluginName: String) throws {
    try db.run("DELETE FROM global_disabled_plugins WHERE plugin_name = ?", [.text(pluginName)])
  }

  func upsertWorkspacePluginState(
    workspaceId: UUID, pluginName: String, isEnabled: Bool, updatedAt: Date
  ) throws {
    try db.run(
      """
      INSERT INTO workspace_plugin_states (workspace_id, plugin_name, enabled, updated_at)
      VALUES (?, ?, ?, ?)
      ON CONFLICT(workspace_id, plugin_name) DO UPDATE SET
        enabled = excluded.enabled,
        updated_at = excluded.updated_at
      """,
      [
        .text(workspaceId.uuidString), .text(pluginName), .integer(isEnabled ? 1 : 0),
        .integer(HarnessConfigPersistence.millis(updatedAt)),
      ]
    )
  }

  func deleteWorkspacePluginState(workspaceId: UUID, pluginName: String) throws -> Bool {
    try db.run(
      "DELETE FROM workspace_plugin_states WHERE workspace_id = ? AND plugin_name = ?",
      [.text(workspaceId.uuidString), .text(pluginName)])
    return try changesCount() > 0
  }

  func loadAndVerifyExtensionState() throws -> HarnessExtensionConfigState {
    var state = HarnessExtensionConfigState()
    let repositoriesSQL =
      "SELECT repo_scope_kind, repo_scope_path, trusted_at FROM trusted_repositories"
    _ = try db.select(repositoriesSQL, []) { statement in
      guard let scope = Self.decodeScope(statement, kindAt: 0, pathAt: 1),
        let trustedAtMillis = statement.optionalInt64(at: 2)
      else { throw Self.corrupt("invalid trusted_repositories row") }
      guard state.trustedRepositories[scope] == nil else {
        throw Self.corrupt("duplicate trusted_repositories key")
      }
      state.trustedRepositories[scope] = HarnessTrustedRepository(
        scope: scope, trustedAt: HarnessConfigPersistence.date(trustedAtMillis))
    }
    _ = try db.select("SELECT plugin_name, updated_at FROM global_disabled_plugins", []) { row in
      guard let pluginName = row.text(at: 0),
        HarnessIdentifier.isValidPluginName(pluginName),
        row.optionalInt64(at: 1) != nil
      else { throw Self.corrupt("invalid global_disabled_plugins row") }
      guard state.plugins.globalDisabled.insert(pluginName).inserted else {
        throw Self.corrupt("duplicate global_disabled_plugins key")
      }
    }
    let workspaceSQL =
      "SELECT workspace_id, plugin_name, enabled, updated_at FROM workspace_plugin_states"
    _ = try db.select(workspaceSQL, []) { statement in
      guard let workspaceId = HarnessConfigPersistence.decodeCanonicalUUID(statement.text(at: 0)),
        let pluginName = statement.text(at: 1),
        HarnessIdentifier.isValidPluginName(pluginName),
        let enabled = statement.optionalInt64(at: 2), enabled == 0 || enabled == 1,
        statement.optionalInt64(at: 3) != nil
      else { throw Self.corrupt("invalid workspace_plugin_states row") }
      guard state.plugins.workspaceOverrides[workspaceId]?[pluginName] == nil else {
        throw Self.corrupt("duplicate workspace_plugin_states key")
      }
      state.plugins.workspaceOverrides[workspaceId, default: [:]][pluginName] = enabled == 1
    }
    return state
  }
}
