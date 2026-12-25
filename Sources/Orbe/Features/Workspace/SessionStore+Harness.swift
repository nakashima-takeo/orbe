import Foundation

extension SessionStore {
  var openHarnessConversationIds: Set<UUID> {
    Set(allTabs().compactMap { $0.tab.harnessBody?.conversationId })
  }

  func tab(forHarnessConversationId id: UUID) -> WorkspaceTab? {
    allTabs().first { $0.tab.harnessBody?.conversationId == id }?.tab
  }

  func containsHarnessConversation(_ id: UUID) -> Bool {
    tab(forHarnessConversationId: id) != nil
  }
}
