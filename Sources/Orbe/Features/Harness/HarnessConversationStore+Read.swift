import Foundation

extension HarnessConversationStore {
  func listConversations(
    workspaceId: UUID? = nil,
    workspaceRootPath: String? = nil,
    cwd: String? = nil,
    restorableOnly: Bool = false
  ) throws -> [HarnessConversationSummary] {
    do {
      return try read {
        try $0.listConversations(
          workspaceId: workspaceId,
          workspaceRootPath: workspaceRootPath,
          cwd: cwd,
          restorableOnly: restorableOnly
        )
      }
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }

  func readOnlyCanonicalCwd(for conversationId: String) -> String? {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(conversationId) else {
      return nil
    }
    return try? read(canonical) { try $0.readOnlyCanonicalCwd(for: canonical) }
  }

  func rootKind(of id: UUID) -> HarnessAgentKind? {
    try? read(id.uuidString) { try $0.rootKind(of: id) }
  }

  func loadConversation(id: String) throws -> HarnessSavedConversation {
    guard let canonical = HarnessConversationPersistence.canonicalUUIDString(id) else {
      throw HarnessStoreError.invalidConversationId(id)
    }
    do {
      guard let saved = try read(canonical, { try $0.loadConversation(id: canonical) }) else {
        throw HarnessStoreError.conversationNotFound(canonical)
      }
      return saved
    } catch {
      faultIfBroken(error)
      throw mapError(error)
    }
  }
}
