import Foundation

extension HarnessConfigStore {
  func setGlobalFallbackPriority(
    _ candidates: [HarnessFallbackCandidate], at now: Date = Date()
  ) throws {
    let database = try requireDatabase()
    try Self.validate(candidates)
    let storedAt = HarnessConfigPersistence.storedInstant(now)
    do {
      try database.transaction {
        if candidates.isEmpty {
          try database.deleteGlobalFallbackPriority()
        } else {
          try database.upsertGlobalFallbackPriority(candidates, updatedAt: storedAt)
        }
      }
      fallbackState.globalChain = candidates
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.fallbackPriorities)
  }

  func recordManualSelection(kind: HarnessAgentKind, model: String?, at: Date = Date()) throws {
    let database = try requireDatabase()
    if let model, !HarnessIdentifier.isValidModelName(model) {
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
    if let invalid = chain.first(where: { !HarnessIdentifier.isValidModelName($0.model) }) {
      throw HarnessConfigStoreError.invalidModel(invalid.model)
    }
  }
}
