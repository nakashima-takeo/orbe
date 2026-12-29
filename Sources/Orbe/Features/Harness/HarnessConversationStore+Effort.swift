import Foundation

extension HarnessConversationStore {
  @discardableResult
  func saveEffortCandidates(
    _ candidates: [String: HarnessEffortCandidates], removing removed: Set<String> = [],
    kind: HarnessAgentKind, at now: Date = Date()
  ) -> Bool {
    guard let database else { return true }
    let storedAt = HarnessConversationPersistence.storedInstant(now)
    do {
      try database.transaction {
        for (model, candidates) in candidates {
          try database.upsertEffortCandidates(
            candidates, kind: kind, model: model, updatedAt: storedAt)
        }
        for model in removed {
          try database.deleteEffortCandidates(kind: kind, model: model)
        }
      }
      return true
    } catch {
      NSLog("%@", "[harness] failed to save effort candidates for \(kind.rawValue): \(error)")
      faultIfBroken(error)
      return false
    }
  }

  func loadEffortCandidates() -> [HarnessAgentKind: [String: HarnessEffortCandidates]] {
    guard let database else { return [:] }
    do {
      return try database.loadEffortCandidates()
    } catch {
      NSLog("%@", "[harness] failed to load effort candidates: \(error)")
      faultIfBroken(error)
      return [:]
    }
  }
}
