import Foundation
import Observation

/// 設定 DB の変更の種類（変更通知で配る）。
enum HarnessConfigChangeKind: Equatable, Sendable {
  case fallbackPriorities
  case reservedPools
  case manualSelection
  case trust
  case databaseFault
}

/// ハーネス設定 DB の `@MainActor` 窓口。
/// 起動時の拒否・`close()`・実行中の破損時は接続とメモリ上の全キャッシュを同時に空にして安全側へ倒す。
/// 書き込みの確定・破損の検知・`close()` のたびに `changeRevision` を進め、変更の種類を同期で通知する。
@MainActor
@Observable
final class HarnessConfigStore {
  @ObservationIgnored private var database: HarnessConfigDatabase? {
    didSet { isAvailable = database != nil }
  }
  @ObservationIgnored private(set) var unavailableReason: String?
  @ObservationIgnored private var trustRecordsByKey: [HarnessTrustKey: HarnessTrustRecord]
  @ObservationIgnored var fallbackState: HarnessFallbackConfigState {
    didSet { reservedPools = fallbackState.reservedPools }
  }
  @ObservationIgnored var instructionState: HarnessConfigInstructionState
  @ObservationIgnored var onFault: ((String) -> Void)?
  @ObservationIgnored private var didNotifyFault = false
  @ObservationIgnored private var changeObservers: [UUID: (HarnessConfigChangeKind) -> Void] = [:]

  private(set) var isAvailable: Bool
  private(set) var reservedPools: Set<HarnessQuotaPoolKey>
  private(set) var changeRevision: UInt64 = 0

  init(
    opening: HarnessConfigPersistence.Opening,
    onFault: ((String) -> Void)? = nil
  ) {
    self.onFault = onFault
    switch opening {
    case .opened(let opened):
      self.database = opened.database
      self.isAvailable = true
      self.unavailableReason = nil
      self.trustRecordsByKey = opened.initialState.trustRecords
      self.fallbackState = opened.initialState.fallback
      self.reservedPools = opened.initialState.fallback.reservedPools
      self.instructionState = opened.initialState.instructions
    case .refused(let reason):
      self.database = nil
      self.isAvailable = false
      self.unavailableReason = reason
      self.trustRecordsByKey = [:]
      self.fallbackState = .empty
      self.reservedPools = []
      self.instructionState = .empty
    }
  }

  func addChangeObserver(_ handler: @escaping (HarnessConfigChangeKind) -> Void) -> UUID {
    let id = UUID()
    changeObservers[id] = handler
    return id
  }

  func removeChangeObserver(_ id: UUID) {
    changeObservers.removeValue(forKey: id)
  }

  /// 書き込みの確定後に呼ぶ。リビジョンを進めて全購読者へ同期で配る。
  func notifyChange(_ kind: HarnessConfigChangeKind) {
    changeRevision &+= 1
    for handler in Array(changeObservers.values) {
      handler(kind)
    }
  }

  static func open(
    folder: URL? = nil,
    onFault: ((String) -> Void)? = nil
  ) -> HarnessConfigStore {
    HarnessConfigStore(opening: HarnessConfigPersistence.open(folder: folder), onFault: onFault)
  }

  /// 接続を解放して排他ロックを解除し、メモリキャッシュを空にする。
  func close() {
    guard database != nil else { return }
    database = nil
    clearCaches()
    unavailableReason = "database closed"
    notifyChange(.databaseFault)
  }

  func setTrust(
    scope: HarnessRepositoryScope,
    kind: HarnessTrustTargetKind,
    name: String,
    digestSHA256: String,
    at: Date = Date()
  ) throws {
    let database = try requireDatabase()
    guard HarnessConfigPersistence.isValidTargetName(name, kind: kind) else {
      throw HarnessConfigStoreError.invalidTargetName(name)
    }
    guard HarnessConfigPersistence.isValidDigestSHA256(digestSHA256) else {
      throw HarnessConfigStoreError.invalidDigest(digestSHA256)
    }
    let record = HarnessTrustRecord(
      scope: scope,
      kind: kind,
      name: name,
      digestSHA256: digestSHA256,
      trustedAt: HarnessConfigPersistence.storedInstant(at)
    )
    do {
      try database.transaction {
        try database.upsertTrust(record)
      }
      trustRecordsByKey[record.key] = record
      notifyChange(.trust)
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  @discardableResult
  func revokeTrust(
    scope: HarnessRepositoryScope,
    kind: HarnessTrustTargetKind,
    name: String
  ) throws -> Bool {
    let database = try requireDatabase()
    guard HarnessConfigPersistence.isValidTargetName(name, kind: kind) else {
      throw HarnessConfigStoreError.invalidTargetName(name)
    }
    let key = HarnessTrustKey(scope: scope, kind: kind, name: name)
    do {
      let removed = try database.transaction {
        try database.deleteTrust(scope: scope, kind: kind, name: name)
      }
      trustRecordsByKey.removeValue(forKey: key)
      notifyChange(.trust)
      return removed
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func trustedDigest(
    scope: HarnessRepositoryScope,
    kind: HarnessTrustTargetKind,
    name: String
  ) -> String? {
    guard isAvailable else { return nil }
    return trustRecordsByKey[HarnessTrustKey(scope: scope, kind: kind, name: name)]?.digestSHA256
  }

  func trustRecords(scope: HarnessRepositoryScope? = nil) -> [HarnessTrustRecord] {
    guard isAvailable else { return [] }
    let filtered = trustRecordsByKey.values.filter { record in
      scope == nil || record.scope == scope
    }
    return filtered.sorted { lhs, rhs in
      if lhs.scope.kind.rawValue != rhs.scope.kind.rawValue {
        return lhs.scope.kind.rawValue < rhs.scope.kind.rawValue
      }
      if !lhs.scope.path.utf8.elementsEqual(rhs.scope.path.utf8) {
        return lhs.scope.path.utf8.lexicographicallyPrecedes(rhs.scope.path.utf8)
      }
      if lhs.kind.rawValue != rhs.kind.rawValue {
        return lhs.kind.rawValue < rhs.kind.rawValue
      }
      return lhs.name.utf8.lexicographicallyPrecedes(rhs.name.utf8)
    }
  }

  @discardableResult
  func deleteWorkspaceData(workspaceId: UUID) throws -> Int {
    let database = try requireDatabase()
    do {
      let deleted = try database.transaction {
        try database.deleteWorkspaceData(workspaceId: workspaceId)
      }
      fallbackState.workspaceChains.removeValue(forKey: workspaceId)
      fallbackState.workspaceRoleChains.removeValue(forKey: workspaceId)
      instructionState.workspaceInstructions.removeValue(forKey: workspaceId)
      notifyChange(.fallbackPriorities)
      return deleted
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func snapshot() -> HarnessConfigSnapshot {
    guard isAvailable else {
      return .unavailable(reason: unavailableReason)
    }
    return HarnessConfigSnapshot(
      isAvailable: true,
      unavailableReason: nil,
      trustRecords: trustRecordsByKey,
      fallback: fallbackState,
      instructions: instructionState
    )
  }

  func requireDatabase() throws -> HarnessConfigDatabase {
    guard let database else {
      throw HarnessConfigStoreError.databaseUnavailable(unavailableReason ?? "unknown reason")
    }
    return database
  }

  private func clearCaches() {
    trustRecordsByKey = [:]
    fallbackState = .empty
    instructionState = .empty
  }

  func faultIfBroken(_ error: Error) {
    guard let sqliteError = error as? SQLiteError, sqliteError.isBroken else { return }
    guard database != nil else { return }
    let reason = "harness config database broke while running: \(sqliteError)"
    NSLog("%@", "[harness] \(reason)")
    database = nil
    clearCaches()
    unavailableReason = reason
    if !didNotifyFault {
      didNotifyFault = true
      onFault?(reason)
    }
    notifyChange(.databaseFault)
  }

  func mapError(_ error: Error) -> HarnessConfigStoreError {
    if let storeError = error as? HarnessConfigStoreError { return storeError }
    return .operationFailed(String(describing: error))
  }
}
