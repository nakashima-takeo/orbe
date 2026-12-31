import Foundation

extension SessionController {
  func ensureHome() {
    store.ensureHome(rootPath: HomeFolder.url.path) { ws in
      makeHomeTab(in: ws, group: group(for: HomeFolder.url.path, in: ws))
    }
    if let homeIndex = store.homeIndex { syncLastEmittedTitles(in: workspaces[homeIndex]) }
    scheduleSave()
  }

  func switchWorkspace(to index: Int) {
    attention.markVisibleTabRead()
    guard store.setActiveWorkspace(index) else { return }
    activateCurrent()
    scheduleSave()
  }

  func activateCurrent() {
    store.recordWorkspaceUse(current)
    selectionDidChange()
    notify(.activeWorkspaceChanged)
  }

  @discardableResult
  func createWorkspace(name: String, rootPath: String, openedByJob: Bool = false) -> UUID? {
    let trimmed = name.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { return nil }
    attention.markVisibleTabRead()
    store.createWorkspace(name: trimmed, rootPath: rootPath)
    openTab(workspaceIndex: activeWorkspace, cwd: current.rootPath, openedByJob: openedByJob)
    notify(.activeWorkspaceChanged)
    return store.current.id
  }

  func renameWorkspace(_ index: Int, to name: String) {
    guard store.renameWorkspace(index, to: name) else { return }
    notify(.chromeChanged)
    scheduleSave()
  }

  func setWorkspaceDir(_ index: Int, to path: String) {
    guard store.setWorkspaceDir(index, to: path) else { return }
    for tab in workspaces[index].tabs { emitTitleIfChanged(of: tab) }
    notify(.chromeChanged)
    scheduleSave()
    onWorkspaceDirChanged?()
  }
}
