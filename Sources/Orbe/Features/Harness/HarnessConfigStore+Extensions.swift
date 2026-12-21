import Foundation

/// リポジトリ単位の信頼とプラグイン有効／無効の読み書き。書き込みは 1 トランザクションの確定後にだけ
/// キャッシュを更新して変更を通知する。
extension HarnessConfigStore {
  func setRepositoryTrust(scope: HarnessRepositoryScope, at: Date = Date()) throws {
    let database = try requireDatabase()
    let repository = HarnessTrustedRepository(
      scope: scope, trustedAt: HarnessConfigPersistence.storedInstant(at))
    do {
      try database.transaction {
        try database.upsertTrustedRepository(repository)
      }
      extensionState.trustedRepositories[scope] = repository
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.trust)
  }

  /// ファイルシステムを参照しないため、削除済みのパスのスコープも取り消せる。
  @discardableResult
  func revokeRepositoryTrust(scope: HarnessRepositoryScope) throws -> Bool {
    let database = try requireDatabase()
    let removed: Bool
    do {
      removed = try database.transaction {
        try database.deleteTrustedRepository(scope: scope)
      }
      extensionState.trustedRepositories.removeValue(forKey: scope)
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.trust)
    return removed
  }

  func isRepositoryTrusted(scope: HarnessRepositoryScope) -> Bool {
    snapshot().isRepositoryTrusted(scope: scope)
  }

  /// スコープの生 UTF-8 昇順。
  func trustedRepositories() -> [HarnessTrustedRepository] {
    guard isAvailable else { return [] }
    return extensionState.trustedRepositories.values.sorted {
      Self.scopePrecedes($0.scope, $1.scope)
    }
  }

  /// グローバルの有効化は行削除へ正規化し、workspace は明示の有効／無効を上書きとして保存する。
  func setPluginEnabled(
    _ enabled: Bool, for pluginName: String, scope: HarnessPluginScope, at: Date = Date()
  ) throws {
    let database = try requireDatabase()
    guard HarnessIdentifier.isValidPluginName(pluginName) else {
      throw HarnessConfigStoreError.invalidPluginName(pluginName)
    }
    let storedAt = HarnessConfigPersistence.storedInstant(at)
    do {
      switch scope {
      case .global:
        try database.transaction {
          if enabled {
            try database.deleteGlobalDisabledPlugin(pluginName)
          } else {
            try database.upsertGlobalDisabledPlugin(pluginName, updatedAt: storedAt)
          }
        }
        if enabled {
          extensionState.plugins.globalDisabled.remove(pluginName)
        } else {
          extensionState.plugins.globalDisabled.insert(pluginName)
        }
      case .workspace(let workspaceId):
        try database.transaction {
          try database.upsertWorkspacePluginState(
            workspaceId: workspaceId, pluginName: pluginName, isEnabled: enabled,
            updatedAt: storedAt)
        }
        extensionState.plugins.workspaceOverrides[workspaceId, default: [:]][pluginName] = enabled
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.pluginEnablement)
  }

  /// workspace の上書きを消してグローバル継承へ戻す。
  @discardableResult
  func removeWorkspacePluginOverride(for pluginName: String, workspaceId: UUID) throws -> Bool {
    let database = try requireDatabase()
    guard HarnessIdentifier.isValidPluginName(pluginName) else {
      throw HarnessConfigStoreError.invalidPluginName(pluginName)
    }
    let removed: Bool
    do {
      removed = try database.transaction {
        try database.deleteWorkspacePluginState(workspaceId: workspaceId, pluginName: pluginName)
      }
      extensionState.plugins.workspaceOverrides[workspaceId]?.removeValue(forKey: pluginName)
      if extensionState.plugins.workspaceOverrides[workspaceId]?.isEmpty == true {
        extensionState.plugins.workspaceOverrides.removeValue(forKey: workspaceId)
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.pluginEnablement)
    return removed
  }

  func resolvePluginEnablement(
    for pluginName: String, workspaceId: UUID?
  ) -> HarnessResolvedPluginEnablement {
    snapshot().resolvePluginEnablement(for: pluginName, workspaceId: workspaceId)
  }

  func disabledPlugins(workspaceId: UUID?) -> Set<String> {
    snapshot().disabledPlugins(workspaceId: workspaceId)
  }
}
