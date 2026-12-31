import Foundation

extension SessionController {
  func makeHomeTab(in workspace: Workspace, group: TabGroup) -> WorkspaceTab {
    weak var weakTab: WorkspaceTab?
    let tab = WorkspaceTab(
      id: tabIds.next(), harnessConversationId: UUID(), cwd: HomeFolder.url.path, group: group,
      binding: .dormant, storageScope: .home,
      rebind: { [weak self, weak workspace] in self?.connect(weakTab, workspace) })
    weakTab = tab
    return wire(tab, in: workspace)
  }

  // swiftlint:disable:next function_parameter_count
  func makeDormantHarnessTab(
    id: Int,
    conversationId: UUID,
    cwd: String,
    explicitTitle: String?,
    group: TabGroup,
    in workspace: Workspace
  ) -> WorkspaceTab {
    weak var weakTab: WorkspaceTab?
    let tab = WorkspaceTab(
      id: id,
      harnessConversationId: conversationId,
      origin: origin(of: conversationId),
      cwd: cwd,
      group: group,
      binding: .dormant,
      explicitTitle: explicitTitle,
      rootKind: MainActor.assumeIsolated {
        harnessConversationStore.rootKind(of: conversationId)
      },
      rebind: { [weak self, weak workspace] in self?.connect(weakTab, workspace) }
    )
    weakTab = tab
    tab.harnessBody?.isUsedByJobRun = { [weak self] in
      self?.isUsedByJobRun(conversationId) == true
    }
    return wire(tab, in: workspace)
  }

  private func connect(_ tab: WorkspaceTab?, _ workspace: Workspace?) {
    if let tab { connectConversation(of: tab, in: workspace) }
  }

  private func origin(of conversation: UUID) -> HarnessConversationOrigin {
    MainActor.assumeIsolated {
      harnessRuntime.hubRegistry.activeHub(for: conversation.uuidString)?.origin
        ?? (harnessRuntime.conversationStore.isJobConversation(conversation) ? .job : .manual)
    }
  }
}
