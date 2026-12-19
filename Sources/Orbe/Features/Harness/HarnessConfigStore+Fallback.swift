import Foundation

/// フォールバック優先順・直近手動選択・プール温存の読み書き。書き込みは 1 トランザクションの確定後にだけ
/// キャッシュを更新して変更を通知する。
extension HarnessConfigStore {
  /// グローバルの空リストは行削除へ正規化し、WS の空リストは空の上書きとして保存する。
  func setGlobalFallbackPriority(
    _ chain: [HarnessFallbackCandidate], scope: HarnessFallbackScope, at: Date = Date()
  ) throws {
    let database = try requireDatabase()
    try Self.validate(chain)
    let storedAt = HarnessConfigPersistence.storedInstant(at)
    do {
      switch scope {
      case .global:
        try database.transaction {
          if chain.isEmpty {
            _ = try database.deleteGlobalFallbackPriority()
          } else {
            try database.upsertGlobalFallbackPriority(chain, updatedAt: storedAt)
          }
        }
        fallbackState.globalChain = chain
      case .workspace(let workspaceId):
        try database.transaction {
          try database.upsertWorkspaceFallbackPriority(
            workspaceId: workspaceId, chain: chain, updatedAt: storedAt)
        }
        fallbackState.workspaceChains[workspaceId] = chain
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.fallbackPriorities)
  }

  /// WS の上書きを消してグローバル継承へ戻す。
  @discardableResult
  func removeWorkspaceGlobalFallbackPriorityOverride(workspaceId: UUID) throws -> Bool {
    let database = try requireDatabase()
    let removed: Bool
    do {
      removed = try database.transaction {
        try database.deleteWorkspaceFallbackPriority(workspaceId: workspaceId)
      }
      fallbackState.workspaceChains.removeValue(forKey: workspaceId)
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.fallbackPriorities)
    return removed
  }

  func resolveGlobalFallbackPriority(workspaceId: UUID?) -> HarnessResolvedFallbackPriority {
    snapshot().resolveGlobalFallbackPriority(workspaceId: workspaceId)
  }

  func setRoleFallbackPriority(
    _ chain: [HarnessFallbackCandidate], for roleName: String, scope: HarnessFallbackScope,
    at: Date = Date()
  ) throws {
    let database = try requireDatabase()
    guard HarnessConfigPersistence.isValidRoleName(roleName) else {
      throw HarnessConfigStoreError.invalidRoleName(roleName)
    }
    try Self.validate(chain)
    let storedAt = HarnessConfigPersistence.storedInstant(at)
    do {
      switch scope {
      case .global:
        try database.transaction {
          if chain.isEmpty {
            _ = try database.deleteGlobalRoleFallbackPriority(roleName: roleName)
          } else {
            try database.upsertGlobalRoleFallbackPriority(
              roleName: roleName, chain: chain, updatedAt: storedAt)
          }
        }
        fallbackState.globalRoleChains[roleName] = chain.isEmpty ? nil : chain
      case .workspace(let workspaceId):
        try database.transaction {
          try database.upsertWorkspaceRoleFallbackPriority(
            workspaceId: workspaceId, roleName: roleName, chain: chain, updatedAt: storedAt)
        }
        fallbackState.workspaceRoleChains[workspaceId, default: [:]][roleName] = chain
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.fallbackPriorities)
  }

  @discardableResult
  func removeRoleFallbackPriority(
    for roleName: String, scope: HarnessFallbackScope
  ) throws -> Bool {
    let database = try requireDatabase()
    guard HarnessConfigPersistence.isValidRoleName(roleName) else {
      throw HarnessConfigStoreError.invalidRoleName(roleName)
    }
    let removed: Bool
    do {
      switch scope {
      case .global:
        removed = try database.transaction {
          try database.deleteGlobalRoleFallbackPriority(roleName: roleName)
        }
        fallbackState.globalRoleChains.removeValue(forKey: roleName)
      case .workspace(let workspaceId):
        removed = try database.transaction {
          try database.deleteWorkspaceRoleFallbackPriority(
            workspaceId: workspaceId, roleName: roleName)
        }
        fallbackState.workspaceRoleChains[workspaceId]?.removeValue(forKey: roleName)
        if fallbackState.workspaceRoleChains[workspaceId]?.isEmpty == true {
          fallbackState.workspaceRoleChains.removeValue(forKey: workspaceId)
        }
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.fallbackPriorities)
    return removed
  }

  func resolveRoleFallbackPriority(
    for roleName: String, workspaceId: UUID?
  ) -> HarnessResolvedRoleFallbackPriority {
    snapshot().resolveRoleFallbackPriority(for: roleName, workspaceId: workspaceId)
  }

  /// 手動で選んだ CLI とモデルを記憶する（`model == nil` は CLI 既定の選択で、その CLI のモデル記憶を消す）。
  func recordManualSelection(kind: HarnessAgentKind, model: String?, at: Date = Date()) throws {
    let database = try requireDatabase()
    if let model, !HarnessConfigPersistence.isValidModel(model) {
      throw HarnessConfigStoreError.invalidModel(model)
    }
    let storedAt = HarnessConfigPersistence.storedInstant(at)
    do {
      try database.transaction {
        try database.upsertLastManualAgent(kind, updatedAt: storedAt)
        if let model {
          try database.upsertLastManualCLIModel(kind: kind, model: model, updatedAt: storedAt)
        } else {
          try database.deleteLastManualCLIModel(kind: kind)
        }
      }
      fallbackState.lastManualAgent = kind
      fallbackState.lastManualCLIModels[kind] = model
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.manualSelection)
  }

  /// 3 CLI の溝切替。全体の直近 CLI だけを更新し、CLI 別のモデル記憶は保つ。
  func recordManualAgentSelection(kind: HarnessAgentKind, at: Date = Date()) throws {
    let database = try requireDatabase()
    let storedAt = HarnessConfigPersistence.storedInstant(at)
    do {
      try database.transaction {
        try database.upsertLastManualAgent(kind, updatedAt: storedAt)
      }
      fallbackState.lastManualAgent = kind
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.manualSelection)
  }

  func lastManualSelection() -> HarnessManualSelection? {
    isAvailable ? fallbackState.lastManualSelection : nil
  }

  func lastManualModel(for kind: HarnessAgentKind) -> String? {
    isAvailable ? fallbackState.lastManualCLIModels[kind] : nil
  }

  func setPoolReserved(
    _ reserved: Bool, kind: HarnessAgentKind, poolId: String, at: Date = Date()
  ) throws {
    let database = try requireDatabase()
    guard HarnessQuotaPoolKey.isValidPoolId(poolId) else {
      throw HarnessConfigStoreError.invalidPoolId(poolId)
    }
    let key = HarnessQuotaPoolKey(kind: kind, poolId: poolId)
    let storedAt = HarnessConfigPersistence.storedInstant(at)
    do {
      try database.transaction {
        if reserved {
          try database.insertReservedPool(key, updatedAt: storedAt)
        } else {
          try database.deleteReservedPool(key)
        }
      }
      if reserved {
        fallbackState.reservedPools.insert(key)
      } else {
        fallbackState.reservedPools.remove(key)
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.reservedPools)
  }

  func isPoolReserved(kind: HarnessAgentKind, poolId: String) -> Bool {
    reservedPools.contains(HarnessQuotaPoolKey(kind: kind, poolId: poolId))
  }

  func reservedPoolIds(for kind: HarnessAgentKind) -> Set<String> {
    Set(reservedPools.filter { $0.kind == kind }.map(\.poolId))
  }

  private static func validate(_ chain: [HarnessFallbackCandidate]) throws {
    guard chain.count <= HarnessFallbackCandidate.maxChainCount,
      Set(chain).count == chain.count
    else { throw HarnessConfigStoreError.invalidFallbackChain }
    if let invalid = chain.first(where: { !HarnessConfigPersistence.isValidModel($0.model) }) {
      throw HarnessConfigStoreError.invalidModel(invalid.model)
    }
  }
}
