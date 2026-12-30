import AppKit

extension WindowController {
  func handleWindowCommand(_ command: WindowCommand) {
    switch command {
    case .closeTab: closeActiveTab()
    case .showClosedAgentsPalette: showClosedAgentsPalette()
    case .nextTab: nextTab()
    case .prevTab: prevTab()
    case .switchWorkspace: showWorkspacePalette()
    case .launchDefaultAgent: agentLauncher.launchDefault()
    case .showAgentPalette: agentLauncher.showPalette()
    case .showWorktreePalette: showWorktreePalette()
    case .newTab: newTab()
    case .openEditor: openEditor()
    case .renameTab: beginTabRename()
    case .showSettings: showSettingsPalette()
    case .toggleHelp: showHelp()
    case .toggleEditorFace: toggleEditorFace()
    case .findInProject: findInProject()
    case .toggleWindowPin: toggleWindowPin()
    }
  }

  private func closeActiveTab() {
    guard let tab = activeTab else { return }
    DispatchQueue.main.async { [weak self, weak tab] in self?.closeTab(tab, origin: .gesture) }
  }

  private func openEditor() {
    guard let editor = EditorLauncher.resolve() else {
      let alert = NSAlert()
      alert.messageText = localization.string(.editorNotFoundTitle)
      alert.informativeText = localization.string(.editorNotFoundMessage)
      alert.runAppModal()
      return
    }
    EditorLauncher.open(store.baseDirectory(inWorkspaceAt: store.activeWorkspace), editor: editor)
  }

  func handleWindowKeyCommand(_ command: WindowCommand) -> Bool {
    if command == .toggleHelp, model.overlay == .help {
      dismissHelp()
      return true
    }
    guard model.overlay == .none, statusModel.editingIndex == nil else { return false }
    if activeHarnessOwnsKeyRouting {
      return false
    }
    handleWindowCommand(command)
    return true
  }

  var activeHarnessOwnsKeyRouting: Bool {
    guard case .tab(let tab) = presentation else { return false }
    return tab.harnessBody?.hostView.ownsKeyRouting == true
  }
}
