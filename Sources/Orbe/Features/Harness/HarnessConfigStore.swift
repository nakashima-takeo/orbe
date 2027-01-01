import Foundation
import Observation
import os

enum HarnessConfigChangeKind: Equatable, Sendable {
  case fallbackPriorities
  case fallbackPriorityNotes
  case reservedPools
  case manualSelection
  case defaultEfforts
  case trust
  case pluginEnablement
  case pluginRegistration
  case databaseFault
}

@MainActor
@Observable
final class HarnessConfigStore {
  @ObservationIgnored private var database: HarnessConfigDatabase? {
    didSet { isAvailable = database != nil }
  }
  @ObservationIgnored private(set) var unavailableReason: String?
  @ObservationIgnored private var sharedInstructionTrust:
    [HarnessSharedInstructionTrustKey: HarnessSharedInstructionTrustRecord]
  @ObservationIgnored var extensionState: HarnessExtensionConfigState
  @ObservationIgnored var fallbackState: HarnessFallbackConfigState {
    didSet { reservedPools = fallbackState.reservedPools }
  }
  @ObservationIgnored var instructionState: HarnessConfigInstructionState
  @ObservationIgnored var workspaceRoots: () -> [String] = { [] }
  @ObservationIgnored var onFault: ((String) -> Void)?
  @ObservationIgnored private var didNotifyFault = false
  @ObservationIgnored private var changeObservers: [UUID: (HarnessConfigChangeKind) -> Void] = [:]

  private(set) var isAvailable: Bool
  private(set) var reservedPools: Set<HarnessQuotaPoolKey>
  var defaultEfforts: [HarnessAgentKind: [String: String]]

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
      self.sharedInstructionTrust = opened.initialState.sharedInstructionTrust
      self.extensionState = opened.initialState.extensions
      self.fallbackState = opened.initialState.fallback
      self.reservedPools = opened.initialState.fallback.reservedPools
      self.instructionState = opened.initialState.instructions
      self.defaultEfforts = opened.initialState.defaultEfforts
    case .refused(let reason):
      self.database = nil
      self.isAvailable = false
      self.unavailableReason = reason
      self.sharedInstructionTrust = [:]
      self.extensionState = .empty
      self.fallbackState = .empty
      self.reservedPools = []
      self.instructionState = .empty
      self.defaultEfforts = [:]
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

  func notifyChange(_ kind: HarnessConfigChangeKind) {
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

  func close() {
    guard database != nil else { return }
    database = nil
    clearCaches()
    unavailableReason = "database closed"
    notifyChange(.databaseFault)
  }

  func setSharedInstructionTrust(
    scope: HarnessRepositoryScope,
    file: HarnessSharedInstructionFile,
    digestSHA256: String,
    at: Date = Date()
  ) throws {
    let database = try requireDatabase()
    guard HarnessConfigPersistence.isValidDigestSHA256(digestSHA256) else {
      throw HarnessConfigStoreError.invalidDigest(digestSHA256)
    }
    let record = HarnessSharedInstructionTrustRecord(
      scope: scope,
      file: file,
      digestSHA256: digestSHA256,
      trustedAt: HarnessConfigPersistence.storedInstant(at)
    )
    do {
      try database.transaction {
        try database.upsertSharedInstructionTrust(record)
      }
      sharedInstructionTrust[record.key] = record
      notifyChange(.trust)
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  @discardableResult
  func revokeSharedInstructionTrust(
    scope: HarnessRepositoryScope, file: HarnessSharedInstructionFile
  ) throws -> Bool {
    let database = try requireDatabase()
    do {
      let removed = try database.transaction {
        try database.deleteSharedInstructionTrust(scope: scope, file: file)
      }
      sharedInstructionTrust.removeValue(
        forKey: HarnessSharedInstructionTrustKey(scope: scope, file: file))
      notifyChange(.trust)
      return removed
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func trustedSharedInstructionDigest(
    scope: HarnessRepositoryScope, file: HarnessSharedInstructionFile
  ) -> String? {
    snapshot().trustedSharedInstructionDigest(scope: scope, file: file)
  }

  func sharedInstructionTrustRecords(
    scope: HarnessRepositoryScope? = nil
  ) -> [HarnessSharedInstructionTrustRecord] {
    guard isAvailable else { return [] }
    let records = sharedInstructionTrust.values.filter { scope == nil || $0.scope == scope }
    return records.sorted { lhs, rhs in
      if lhs.scope != rhs.scope { return Self.scopePrecedes(lhs.scope, rhs.scope) }
      return lhs.file.rawValue.utf8.lexicographicallyPrecedes(rhs.file.rawValue.utf8)
    }
  }

  static func scopePrecedes(_ lhs: HarnessRepositoryScope, _ rhs: HarnessRepositoryScope) -> Bool {
    if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
    return lhs.path.utf8.lexicographicallyPrecedes(rhs.path.utf8)
  }

  @discardableResult
  func deleteWorkspaceData(workspaceId: UUID) throws -> Int {
    let database = try requireDatabase()
    do {
      let deleted = try database.transaction {
        try database.deleteWorkspaceData(workspaceId: workspaceId)
      }
      let removedPluginOverrides =
        extensionState.plugins.workspaceOverrides.removeValue(forKey: workspaceId) != nil
      instructionState.workspaceInstructions.removeValue(forKey: workspaceId)
      if removedPluginOverrides { notifyChange(.pluginEnablement) }
      return deleted
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func snapshot() -> HarnessConfigSnapshot {
    guard isAvailable else {
      return .unavailable(reason: unavailableReason, workspaceRoots: workspaceRoots())
    }
    return HarnessConfigSnapshot(
      isAvailable: true,
      unavailableReason: nil,
      sharedInstructionTrust: sharedInstructionTrust,
      extensions: extensionState,
      fallback: fallbackState,
      instructions: instructionState,
      workspaceRoots: workspaceRoots()
    )
  }

  func requireDatabase() throws -> HarnessConfigDatabase {
    guard let database else {
      throw HarnessConfigStoreError.databaseUnavailable(unavailableReason ?? "unknown reason")
    }
    return database
  }

  private func clearCaches() {
    sharedInstructionTrust = [:]
    extensionState = .empty
    fallbackState = .empty
    instructionState = .empty
    defaultEfforts = [:]
  }

  func faultIfBroken(_ error: Error) {
    guard let sqliteError = error as? SQLiteError, sqliteError.isBroken else { return }
    guard database != nil else { return }
    let reason = "harness config database broke while running: \(sqliteError)"
    Log.harness.error(
      """
      config database broken: \(Log.errorSummary(sqliteError), privacy: .public) \
      (\(String(describing: sqliteError), privacy: .private))
      """)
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
    return .operationFailed(HarnessStoreOperationFailure(error))
  }
}
