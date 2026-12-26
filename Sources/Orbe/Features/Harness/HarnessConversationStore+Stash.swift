import Foundation

extension HarnessConversationStore {
  func pruneOrphanedDraftData(holding: Set<String>) {
    guard let database else { return }
    let normalized = Set(holding.compactMap(HarnessConversationPersistence.canonicalUUIDString))
    do {
      try database.transaction { try database.pruneOrphanedDraftData(holding: normalized) }
    } catch {
      NSLog("%@", "[harness] failed to prune orphaned drafts: \(error)")
      faultIfBroken(error)
    }
  }

  func saveStash(_ items: [HarnessStashItem], conversationId: String) {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(conversationId) else {
      return
    }
    guard let database else {
      unsavedStashes[canonical] = items
      return
    }
    do {
      let written = try database.transaction {
        guard try database.hasConversation(id: canonical) else { return false }
        try database.replaceStash(items, conversationId: canonical)
        return true
      }
      unsavedStashes[canonical] = written || items.isEmpty ? nil : items
    } catch {
      NSLog("%@", "[harness] failed to save stash \(canonical): \(error)")
      unsavedStashes[canonical] = items
      faultIfBroken(error)
    }
  }

  func loadStash(conversationId: String) throws -> [HarnessStashItem] {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(conversationId) else {
      throw HarnessStoreError.invalidConversationId(conversationId)
    }
    let database = try requireDatabase()
    do {
      return try database.loadStash(conversationId: canonical)
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  var unsavedStashCount: Int {
    unsavedStashes.values.reduce(0) { $0 + $1.count }
  }

  func unsavedStashCount(conversationId: String) -> Int {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(conversationId) else {
      return 0
    }
    return unsavedStashes[canonical]?.count ?? 0
  }

  func discardUnsavedStash(conversationId: String) {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(conversationId) else {
      return
    }
    unsavedStashes[canonical] = nil
  }
}
