import Foundation

extension SessionStore {
  /// 全 workspace で現在開いているハーネスタブの会話 ID 集合。
  var openHarnessConversationIds: Set<UUID> {
    Set(allTabs().compactMap { $0.tab.harnessBody?.conversationId })
  }

  /// 全 workspace から指定会話 ID を持つハーネスタブを引く。
  func tab(forHarnessConversationId id: UUID) -> WorkspaceTab? {
    allTabs().first { $0.tab.harnessBody?.conversationId == id }?.tab
  }

  /// 全 workspace を通じて指定 `conversationId` のハーネスタブが存在するか。
  func containsHarnessConversation(_ id: UUID) -> Bool {
    tab(forHarnessConversationId: id) != nil
  }
}
