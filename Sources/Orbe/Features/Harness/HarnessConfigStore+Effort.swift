import Foundation

extension HarnessConfigStore {
  func setDefaultEffort(
    _ effort: String?, kind: HarnessAgentKind, model: String, at now: Date = Date()
  ) throws {
    let database = try requireDatabase()
    guard HarnessIdentifier.isValidModelName(model) else {
      throw HarnessConfigStoreError.invalidModel(model)
    }
    if let effort, !HarnessIdentifier.isValidModelName(effort) {
      throw HarnessConfigStoreError.invalidEffort(effort)
    }
    let storedAt = HarnessConfigPersistence.storedInstant(now)
    do {
      try database.transaction {
        if let effort {
          try database.upsertDefaultEffort(effort, kind: kind, model: model, updatedAt: storedAt)
        } else {
          try database.deleteDefaultEffort(kind: kind, model: model)
        }
      }
      defaultEfforts[kind, default: [:]][model] = effort
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
    notifyChange(.defaultEfforts)
  }

  func defaultEffort(kind: HarnessAgentKind, model: String) -> String? {
    defaultEfforts[kind]?[model]
  }
}
