import Foundation

@MainActor
struct WorktreeStart {
  let creation: WorktreeDeviceCreation
  let sources: WorktreeStartSourceProvider
  let opening: Task<SessionController.ConversationOpening, Never>

  func cancel(_ reason: L10nKey) {
    creation.stop(reason)
    sources.changed()
  }
}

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

  func hasTab(in folder: String) -> Bool {
    !WorktreeTabAssignment.contained(tabUsage().tabs, path: \.cwd, in: [folder]).isEmpty
  }

  @MainActor
  func startSources(
    in workspace: Workspace, purpose: WorktreeRepoFacts.Purpose
  ) -> WorktreeStartSourceProvider {
    WorktreeStartSourceProvider(
      facts: WorktreeRepoFacts(
        cwd: workspace.rootPath, localization: localization,
        worktreeTemplate: settingsStore.effective(override: workspace.settingsOverride)[
          SettingKeys.worktreeDir],
        gitHub: gitHub, purpose: purpose),
      openLists: openLists)
  }

  @MainActor
  func cancelWorktreeStarts() -> Task<Void, Never>? {
    guard !worktreeStarts.isEmpty else { return nil }
    let starts = Array(worktreeStarts.values)
    for start in starts { start.cancel(.conversationStartQuitting) }
    return Task { for start in starts { _ = await start.opening.value } }
  }
}
