import Foundation

extension SessionController {
  func ensureHome() {
    store.ensureHome(rootPath: HomeFolder.url.path) { ws in
      makeHomeTab(in: ws, group: group(for: HomeFolder.url.path, in: ws))
    }
    scheduleSave()
  }

  func switchWorkspace(to index: Int) {
    guard store.setActiveWorkspace(index) else { return }
    activateCurrent()
    scheduleSave()
  }

  func activateCurrent() {
    store.recordWorkspaceUse(current)
    selectionDidChange()
    onChange?(.activeWorkspaceChanged)
  }

  @discardableResult
  func createWorkspace(name: String, rootPath: String, openedByJob: Bool = false) -> UUID? {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    store.createWorkspace(name: trimmed, rootPath: rootPath)
    openTab(workspaceIndex: activeWorkspace, cwd: current.rootPath, openedByJob: openedByJob)
    onChange?(.activeWorkspaceChanged)
    return store.current.id
  }

  func renameWorkspace(_ index: Int, to name: String) {
    guard store.renameWorkspace(index, to: name) else { return }
    if index == activeWorkspace { onChange?(.chromeChanged) }
    scheduleSave()
  }

  func setWorkspaceDir(_ index: Int, to path: String) {
    guard store.setWorkspaceDir(index, to: path) else { return }
    if index == activeWorkspace { onChange?(.chromeChanged) }
    scheduleSave()
    onWorkspaceDirChanged?()
  }
}
