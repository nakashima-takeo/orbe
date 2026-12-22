import Foundation

/// Stash の永続。会話の行がまだ無い・書き込めなかった一覧はメモリに控え、会話の同期と同じトランザクションで書く。
extension HarnessConversationStore {
  /// 会話の Stash を最新の一覧で置き換える。書けなかった空の一覧も「すべて取り除いた」内容として控える
  /// （忘れると、取り除いた Stash が再起動後に現れる）。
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

  /// DB に書けていない Stash の件数（全会話）。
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
