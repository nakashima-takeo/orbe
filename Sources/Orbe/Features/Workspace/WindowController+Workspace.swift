import AppKit

extension WindowController {
  func ensureHome() {
    store.ensureHome(rootPath: HomeFolder.url.path) { ws in
      makeHomeTab(in: ws, group: session.group(for: HomeFolder.url.path, in: ws))
    }
    session.scheduleSave()
  }

  func switchWorkspace(to index: Int) {
    guard store.setActiveWorkspace(index) else { return }
    activateCurrent()
    session.scheduleSave()
  }

  func activateCurrent() {
    store.recordWorkspaceUse(current)
    renderSelection()
    applyActiveWorkspaceConfig()
  }

  @discardableResult
  func createWorkspace(name: String, rootPath: String, openedByJob: Bool = false) -> UUID? {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    store.createWorkspace(name: trimmed, rootPath: rootPath)
    openTab(workspaceIndex: activeWorkspace, cwd: current.rootPath, openedByJob: openedByJob)
    applyActiveWorkspaceConfig()
    return store.current.id
  }

  func renameWorkspace(_ index: Int, to name: String) {
    guard store.renameWorkspace(index, to: name) else { return }
    if index == activeWorkspace { refreshChrome() }
    session.scheduleSave()
  }

  func setWorkspaceDir(_ index: Int, to path: String) {
    guard store.setWorkspaceDir(index, to: path) else { return }
    if index == activeWorkspace { refreshChrome() }
    session.scheduleSave()
    session.onWorkspaceDirChanged?()
  }

  func closeWorkspace(_ index: Int, origin: TabCloseOrigin) {
    guard !isTerminatingHarness, workspaces.indices.contains(index),
      store.removalBlocker(index) == nil
    else { return }
    guard origin == .gesture else {
      performCloseWorkspace(index, origin: origin)
      return
    }
    let workspace = workspaces[index]
    whenJobsReady { [weak self, weak workspace] in
      guard let self, let workspace else { return }
      self.beginClosing(workspace)
    }
  }

  private func beginClosing(_ workspace: Workspace) {
    beginGestureClose(
      GestureCloseTarget(
        scope: .workspace,
        evaluate: { [weak self, weak workspace] in
          guard let self, let workspace,
            let currentIndex = self.workspaces.firstIndex(where: { $0 === workspace }),
            self.store.removalBlocker(currentIndex) == nil
          else { return nil }
          let unsaved = self.store.groups(in: workspace).flatMap {
            self.faces(of: $0).unsavedDocuments()
          }
          return GestureCloseState(
            unsaved: unsaved,
            busyHarnessCount: self.activeOrWaitingHarnessCount(in: workspace),
            jobs: self.jobsToConfirm?(workspace.id) ?? HarnessCloseGate.WorkspaceJobs())
        },
        perform: { [weak self, weak workspace] in
          guard let self, let workspace,
            let currentIndex = self.workspaces.firstIndex(where: { $0 === workspace })
          else { return }
          self.performCloseWorkspace(currentIndex, origin: .gesture)
        }
      ))
  }

  private func performCloseWorkspace(_ index: Int, origin: TabCloseOrigin) {
    guard !isTerminatingHarness, workspaces.indices.contains(index) else { return }
    let ws = workspaces[index]
    let outcome = store.closeWorkspace(index, origin: origin)
    if case .invalid = outcome { return }
    dismissSettingsPaletteIfBound(to: ws.id)
    closeHarnessConversations(of: ws.tabs, in: ws, origin: origin)
    MainActor.assumeIsolated {
      do {
        _ = try harnessConfigStore.deleteWorkspaceData(workspaceId: ws.id)
      } catch {
        NSLog("%@", "[harness] failed to delete workspace config data: \(error)")
      }
    }
    session.onWorkspaceRemoved?(ws.id)
    let selected: WorkspaceTab?
    switch outcome {
    case .invalid:
      return
    case .activeChanged(let selectedTab):
      selected = selectedTab
      activateCurrent()
    case .backgroundChanged(let selectedTab):
      selected = selectedTab
      refreshChrome()
    }
    finishClosing(ws.tabs, selected: selected)
    releaseFacesOfRemovedGroups()
    reloadPalette(resetToActive: origin == .gesture)
    session.scheduleSave()
    session.collectCustomSoundGarbage()
  }

  private func dismissSettingsPaletteIfBound(to removedId: UUID) {
    guard model.settingsPalette?.workspaceId == removedId else { return }
    if model.overlay == .settingsPalette {
      dismissPalette()
    } else {
      model.settingsPalette?.settleSubpalette()
      model.settingsPalette = nil
    }
  }
}
