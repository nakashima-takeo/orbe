import Foundation

extension SessionStore {
  /// 全 workspace で現在開いているハーネスタブの会話 ID 集合（正規大文字 UUID）。
  var openHarnessConversationIds: Set<String> {
    Set(allTabs().compactMap { $0.tab.harnessBody?.conversationId.uuidString })
  }

  /// 全 workspace から指定会話 ID を持つハーネスタブを引く。
  func tab(forHarnessConversationId id: UUID) -> WorkspaceTab? {
    allTabs().first { $0.tab.harnessBody?.conversationId == id }?.tab
  }
}
