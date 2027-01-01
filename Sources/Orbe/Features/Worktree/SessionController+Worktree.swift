import Foundation

extension SessionController {
  func openWorktree(
    at path: String, target: WorktreeLaunchTarget, firstInput: String?, in workspace: Workspace?,
    selection: NewTabSelection = .tab
  ) -> OpenedTab? {
    guard let index = workspaces.firstIndex(where: { $0 === workspace }) else { return nil }
    switch target {
    case .agent(let option):
      return launchConversation(
        option, workspaceIndex: index, cwd: path, firstInput: firstInput, selection: selection)
    case .shell:
      return openTab(workspaceIndex: index, cwd: path, selection: selection)
    }
  }
}
