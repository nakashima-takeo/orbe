import Foundation

extension SessionController {
  func tabUsage() -> WorktreeUsage {
    let active = activeTab
    return WorktreeUsage(
      tabs: store.allTabs().map { ref in
        WorktreeTabSnapshot(
          cwd: worktreeSnapshotCwd(for: ref.tab),
          title: ref.tab.displayTitle(workspaceRoot: workspaces[ref.workspaceIndex].rootPath),
          agentState: ref.tab.agentState, isActive: ref.tab === active)
      })
  }

  private func worktreeSnapshotCwd(for tab: WorkspaceTab) -> String {
    guard !isTerminatingHarness, !tab.activated, let body = tab.harnessBody,
      case .dormant = body.binding
    else {
      return tab.cwd
    }
    let canonical: String? = MainActor.assumeIsolated {
      harnessConversationStore.readOnlyCanonicalCwd(for: body.conversationId.uuidString)
    }
    return canonical ?? tab.cwd
  }
}
