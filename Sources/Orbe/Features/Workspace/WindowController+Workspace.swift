import AppKit

extension WindowController {
  func closeWorkspace(_ index: Int) {
    guard !isTerminatingHarness, workspaces.indices.contains(index),
      store.removalBlocker(index) == nil
    else { return }
    let workspace = workspaces[index]
    session.whenJobsReady { [weak self, weak workspace] in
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
            jobs: self.session.jobsToConfirm?(workspace.id) ?? HarnessCloseGate.WorkspaceJobs())
        },
        perform: { [weak self, weak workspace] in
          guard let self, let workspace,
            let currentIndex = self.workspaces.firstIndex(where: { $0 === workspace })
          else { return }
          self.session.closeWorkspace(currentIndex, origin: .gesture)
        }
      ))
  }

  func dismissSettingsPaletteIfBound(to removedId: UUID) {
    guard model.settingsPalette?.workspaceId == removedId else { return }
    if model.overlay == .settingsPalette {
      dismissPalette()
    } else {
      model.settingsPalette?.settleSubpalette()
      model.settingsPalette = nil
    }
  }
}
