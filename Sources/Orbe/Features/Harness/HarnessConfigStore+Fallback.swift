import Foundation

extension HarnessConfigStore {
  func setGlobalFallbackPriority(
    _ candidates: [HarnessFallbackCandidate], at now: Date = Date()
  ) throws {
    let database = try requireDatabase()
    let chain = try Self.validateAndNormalize(candidates)
    let keysChanged = fallbackState.globalChain.map(\.key) != chain.map(\.key)
    let storedAt = HarnessConfigPersistence.storedInstant(now)
    do {
      try database.transaction {
        if chain.isEmpty {
          try database.deleteGlobalFallbackPriority()
        } else {
          try database.upsertGlobalFallbackPriority(chain, updatedAt: storedAt)
        }
      }
      fallbackState.globalChain = chain
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(keysChanged ? .fallbackPriorities : .fallbackPriorityNotes)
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

  private static func validateAndNormalize(
    _ chain: [HarnessFallbackCandidate]
  ) throws -> [HarnessFallbackCandidate] {
    guard chain.count <= HarnessFallbackCandidate.maxChainCount,
      Set(chain.map(\.key)).count == chain.count
    else { throw HarnessConfigStoreError.invalidFallbackChain }
    return try chain.map { candidate in
      guard HarnessIdentifier.isValidModelName(candidate.model) else {
        throw HarnessConfigStoreError.invalidModel(candidate.model)
      }
      guard let raw = candidate.note else { return candidate }
      switch HarnessFallbackCandidate.normalizeNote(raw) {
      case .success(let note):
        return HarnessFallbackCandidate(kind: candidate.kind, model: candidate.model, note: note)
      case .failure(let error):
        throw HarnessConfigStoreError.invalidFallbackNote(error)
      }
    }
  }
}
