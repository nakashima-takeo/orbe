import Foundation

extension SessionController {
  func rememberWindowSize(_ size: WindowSize) {
    store.setWindowSize(size)
    scheduleSave()
  }

  func rememberWorktreeBase(_ base: String, in workspace: Workspace) {
    guard workspaces.contains(where: { $0 === workspace }) else { return }
    workspace.lastWorktreeBase = base
    scheduleSave()
  }

  func scheduleSave() {
    MainActor.assumeIsolated {
      saveDelay.run(after: 1.0) { [weak self] in self?.saveNow() }
    }
  }

  @discardableResult
  func flushSave() -> Bool {
    MainActor.assumeIsolated { saveDelay.cancel() }
    return saveNow()
  }

  @discardableResult
  private func saveNow() -> Bool {
    WorkspacePersistence.save(snapshotFile())
  }

  private func snapshotFile() -> WorkspacesFile {
    WorkspacesFile(
      version: WorkspacePersistence.version,
      activeWorkspace: activeWorkspace,
      workspaces: workspaces.map { ws in
        WorkspaceState(
          name: ws.name, rootPath: ws.rootPath,
          activeTab: store.screen.selectedTabIndex(in: ws) ?? 0,
          tabs: ws.tabs.map { $0.tabState() },
          groups: store.groups(in: ws).compactMap { $0.groupState() },
          lastUsedAt: ws.lastUsedAt, settingsOverride: ws.settingsOverride,
          lastWorktreeBase: ws.lastWorktreeBase, id: ws.id)
      },
      windowSize: store.screen.windowSize, homeWorkspaceId: store.home?.workspaceId,
      homeSelected: store.isHomeTabSelected ? true : nil)
  }
}
