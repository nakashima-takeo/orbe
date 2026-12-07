import Foundation

/// ハーネス設定 DB の `@MainActor` 窓口。
/// 起動時拒否・`close()`・運転中破損時は接続とメモリ上の全キャッシュを同時に空にして安全側へ倒す。
@MainActor
final class HarnessConfigStore {
  private var database: HarnessConfigDatabase?
  private(set) var unavailableReason: String?
  private var trustRecordsByKey: [HarnessTrustKey: HarnessTrustRecord]
  private var globalAssignments: [String: HarnessRoleAssignment]
  private var workspaceAssignments: [UUID: [String: HarnessRoleAssignment]]
  var instructionState: HarnessConfigInstructionState
  var onFault: ((String) -> Void)?
  private var didNotifyFault = false

  var isAvailable: Bool { database != nil }

  init(
    opening: HarnessConfigPersistence.Opening,
    onFault: ((String) -> Void)? = nil
  ) {
    self.onFault = onFault
    switch opening {
    case .opened(let opened):
      self.database = opened.database
      self.unavailableReason = nil
      self.trustRecordsByKey = opened.initialState.trustRecords
      self.globalAssignments = opened.initialState.globalRoleAssignments
      self.workspaceAssignments = opened.initialState.workspaceRoleAssignments
      self.instructionState = opened.initialState.instructions
    case .refused(let reason):
      self.database = nil
      self.unavailableReason = reason
      self.trustRecordsByKey = [:]
      self.globalAssignments = [:]
      self.workspaceAssignments = [:]
      self.instructionState = .empty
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

  func setRoleAssignment(
    _ assignment: HarnessRoleAssignment,
    for roleName: String,
    scope: HarnessRoleAssignmentScope,
    at: Date = Date()
  ) throws {
    let database = try requireDatabase()
    guard HarnessConfigPersistence.isValidRoleName(roleName) else {
      throw HarnessConfigStoreError.invalidRoleName(roleName)
    }
    if let model = assignment.model, !HarnessConfigPersistence.isValidModel(model) {
      throw HarnessConfigStoreError.invalidModel(model)
    }
    let storedAt = HarnessConfigPersistence.storedInstant(at)
    do {
      switch scope {
      case .global:
        try database.transaction {
          try database.upsertGlobalRoleAssignment(
            roleName: roleName, assignment: assignment, updatedAt: storedAt)
        }
        globalAssignments[roleName] = assignment
      case .workspace(let workspaceId):
        try database.transaction {
          try database.upsertWorkspaceRoleAssignment(
            workspaceId: workspaceId, roleName: roleName, assignment: assignment,
            updatedAt: storedAt)
        }
        workspaceAssignments[workspaceId, default: [:]][roleName] = assignment
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  @discardableResult
  func removeRoleAssignment(
    for roleName: String,
    scope: HarnessRoleAssignmentScope
  ) throws -> Bool {
    let database = try requireDatabase()
    guard HarnessConfigPersistence.isValidRoleName(roleName) else {
      throw HarnessConfigStoreError.invalidRoleName(roleName)
    }
    do {
      switch scope {
      case .global:
        let removed = try database.transaction {
          try database.deleteGlobalRoleAssignment(roleName: roleName)
        }
        globalAssignments.removeValue(forKey: roleName)
        return removed
      case .workspace(let workspaceId):
        let removed = try database.transaction {
          try database.deleteWorkspaceRoleAssignment(
            workspaceId: workspaceId, roleName: roleName)
        }
        workspaceAssignments[workspaceId]?.removeValue(forKey: roleName)
        if workspaceAssignments[workspaceId]?.isEmpty == true {
          workspaceAssignments.removeValue(forKey: workspaceId)
        }
        return removed
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func roleAssignment(
    for roleName: String,
    scope: HarnessRoleAssignmentScope
  ) -> HarnessRoleAssignment? {
    guard isAvailable else { return nil }
    switch scope {
    case .global:
      return globalAssignments[roleName]
    case .workspace(let workspaceId):
      return workspaceAssignments[workspaceId]?[roleName]
    }
  }

  func roleAssignments(scope: HarnessRoleAssignmentScope) -> [String: HarnessRoleAssignment] {
    guard isAvailable else { return [:] }
    switch scope {
    case .global:
      return globalAssignments
    case .workspace(let workspaceId):
      return workspaceAssignments[workspaceId] ?? [:]
    }
  }

  func resolveRoleAssignment(
    for roleName: String,
    workspaceId: UUID?
  ) -> HarnessResolvedRoleAssignment {
    guard isAvailable else {
      return HarnessResolvedRoleAssignment(
        assignment: nil, source: .inherited, globalAssignment: nil, workspaceOverride: nil)
    }
    return HarnessResolvedRoleAssignment.resolve(
      roleName: roleName,
      workspaceId: workspaceId,
      global: globalAssignments,
      workspace: workspaceAssignments
    )
  }

  @discardableResult
  func deleteWorkspaceData(workspaceId: UUID) throws -> Int {
    let database = try requireDatabase()
    do {
      let deleted = try database.transaction {
        try database.deleteWorkspaceData(workspaceId: workspaceId)
      }
      workspaceAssignments.removeValue(forKey: workspaceId)
      instructionState.workspaceInstructions.removeValue(forKey: workspaceId)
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
      globalRoleAssignments: globalAssignments,
      workspaceRoleAssignments: workspaceAssignments,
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
    globalAssignments = [:]
    workspaceAssignments = [:]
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
  }

  func mapError(_ error: Error) -> HarnessConfigStoreError {
    if let storeError = error as? HarnessConfigStoreError { return storeError }
    return .operationFailed(String(describing: error))
  }
}
