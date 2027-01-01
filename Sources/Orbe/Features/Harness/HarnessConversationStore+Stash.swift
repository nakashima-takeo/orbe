import Foundation
import os

extension HarnessConversationStore {
  @discardableResult
  func pruneClosedConversations(holding: Set<String> = [], limit: Int? = nil) -> Int {
    guard isAvailable else { return 0 }
    let normalized = Set(holding.compactMap(HarnessConversationPersistence.canonicalUUIDString))
    let targetLimit = limit ?? retention.maxClosedConversations
    do {
      let deleted = try save(Array(unsavedChanges.keys)) {
        try $0.pruneClosedConversations(holding: normalized, limit: targetLimit)
      }
      for id in deleted { removePendingComposerDraft(scope: .conversation(id)) }
      return deleted.count
    } catch {
      Log.harness.warning(
        """
        failed to prune closed conversations: \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      return 0
    }
  }

  func pruneOrphanedDraftData(holding: Set<String>) {
    let normalized = Set(holding.compactMap(HarnessConversationPersistence.canonicalUUIDString))
    writeDraftData("prune orphaned drafts") {
      try $0.pruneOrphanedDraftData(holding: normalized)
    }
  }

  func saveStash(_ items: [HarnessStashItem], scope: HarnessConversationScope) {
    writeDraftData("save stash for \(scope)") {
      try $0.replaceStash(items, scope: scope)
    }
  }

  func moveComposerDraftToStash(
    _ items: [HarnessStashItem], scope: HarnessConversationScope, clearDraft: Bool
  ) -> Bool {
    let saved = writeDraftData("move composer draft to stash for \(scope)") {
      try $0.replaceStash(items, scope: scope)
      if clearDraft { try $0.deleteComposerDraft(scope: scope) }
    }
    if saved { removePendingComposerDraft(scope: scope) }
    return saved
  }

  func loadStash(scope: HarnessConversationScope) throws -> [HarnessStashItem] {
    let database = try requireDatabase()
    do {
      return try database.loadStash(scope: scope)
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func loadComposerDraft(scope: HarnessConversationScope) throws -> String? {
    if let pending = pendingComposerDrafts[scope] { return pending }
    let database = try requireDatabase()
    do {
      return try database.loadComposerDraft(scope: scope)
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func flushPendingComposerDrafts() {
    cancelComposerDraftTimer()
    let pending = pendingComposerDrafts
    guard !pending.isEmpty else { return }
    let saved = writeDraftData("save composer drafts") { database in
      for (scope, draft) in pending {
        try database.replaceComposerDraft(draft, scope: scope)
      }
    }
    if saved {
      for scope in pending.keys { removePendingComposerDraft(scope: scope) }
    }
  }

  func transferHomeOnAdvance(
    to scope: HarnessConversationScope,
    conversationStash: [HarnessStashItem],
    remainingHomeStash: [HarnessStashItem]?,
    movesComposerDraft: Bool,
    isHomeDraftLoaded: Bool
  ) {
    let draft: String? = movesComposerDraft ? pendingComposerDrafts[scope] ?? nil : nil
    removePendingComposerDraft(scope: .home)
    removePendingComposerDraft(scope: scope)
    writeDraftData("transfer Home drafts") { database in
      if let remainingHomeStash { try database.replaceStash(remainingHomeStash, scope: .home) }
      try database.replaceStash(conversationStash, scope: scope)
      try database.replaceComposerDraft(draft, scope: scope)
      if isHomeDraftLoaded { try database.deleteComposerDraft(scope: .home) }
    }
  }

  func finalizeTabClose(conversationId: UUID, isHeldByJob: Bool) {
    guard isAvailable else { return }
    let scope = HarnessConversationScope.conversation(conversationId)
    let id = conversationId.uuidString
    do {
      if !isHeldByJob, try !read(id, { try $0.hasConversation(id: id) }) {
        removePendingComposerDraft(scope: scope)
        writeDraftData("delete drafts for \(id)") {
          try $0.deleteConversationDraftData(conversationId: id)
        }
        return
      }
    } catch {
      faultIfBroken(error)
      guard isAvailable else { return }
      Log.harness.error(
        """
        failed to check conversation \(id, privacy: .public): \
        \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
    }
    guard let pending = pendingComposerDrafts[scope] else { return }
    let saved = writeDraftData("save composer draft for \(id)") {
      try $0.replaceComposerDraft(pending, scope: scope)
    }
    if saved { removePendingComposerDraft(scope: scope) }
  }

  @discardableResult
  private func writeDraftData(
    _ operation: String, _ change: (HarnessConversationDatabase) throws -> Void
  ) -> Bool {
    guard let database else { return false }
    do {
      try database.transaction { try change(database) }
      return true
    } catch {
      Log.harness.error(
        """
        failed to \(operation, privacy: .public): \(Log.errorSummary(error), privacy: .public) \
        (\(String(describing: error), privacy: .private))
        """)
      faultIfBroken(error)
      return false
    }
  }
}
