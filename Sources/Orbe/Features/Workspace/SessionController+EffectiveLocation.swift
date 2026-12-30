import Foundation

extension SessionController {
  struct EffectiveLocation {
    let cwd: String
    let groupKey: String
    let needsGroupConvergence: Bool
  }

  func effectiveLocation(of tab: WorkspaceTab) -> EffectiveLocation {
    guard !isTerminatingHarness, let body = tab.harnessBody, case .dormant = body.binding else {
      return EffectiveLocation(
        cwd: tab.cwd, groupKey: tab.group.key, needsGroupConvergence: false)
    }
    let savedCwd: String? = MainActor.assumeIsolated {
      try? harnessRuntime.conversationStore
        .loadConversation(id: body.conversationId.uuidString).cwd
    }
    guard let savedCwd, savedCwd != tab.cwd else {
      return EffectiveLocation(
        cwd: tab.cwd, groupKey: tab.group.key, needsGroupConvergence: false)
    }
    let effectiveKey = GitWorktreeRoot.root(of: savedCwd)
    return EffectiveLocation(
      cwd: savedCwd, groupKey: effectiveKey, needsGroupConvergence: effectiveKey != tab.group.key)
  }
}
