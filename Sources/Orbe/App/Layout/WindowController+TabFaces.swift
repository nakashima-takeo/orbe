import AppKit

extension WindowController {
  func tabFace(of tab: WorkspaceTab) -> GroupFacesView.TabFace? {
    tabFaces[ObjectIdentifier(tab)]?.face
  }

  func surfaceView(of tab: WorkspaceTab) -> SurfaceView? {
    guard case .terminal(let terminal) = tabFace(of: tab) else { return nil }
    return terminal.surfaceView
  }

  func harnessHost(of tab: WorkspaceTab) -> HarnessTabHostView? {
    guard case .harness(let host) = tabFace(of: tab) else { return nil }
    return host
  }

  func makeTerminalFace(of tab: WorkspaceTab) {
    guard let terminal = tab.terminalBody?.terminal, tabFace(of: tab) == nil else { return }
    let surfaceView = SurfaceView(frame: .zero, terminal: terminal)
    surfaceView.onWindowCommand = { [weak self] command in self?.handleWindowCommand(command) }
    let face = SurfaceScrollView(surfaceView: surfaceView)
    face.onRecover = { [weak terminal] in terminal?.recover() }
    face.show(terminal.status)
    tabFaces[ObjectIdentifier(tab)] = (tab, .terminal(face))
  }

  func showTerminalStatus(of tab: WorkspaceTab) {
    guard let status = tab.terminalBody?.terminal.status,
      case .terminal(let face) = tabFace(of: tab)
    else { return }
    face.show(status)
  }

  func releaseTabFaces(of tabs: [WorkspaceTab]) {
    for tab in tabs {
      harnessHost(of: tab)?.detach()
      tabFaces[ObjectIdentifier(tab)] = nil
    }
  }

  func focusFace(of tab: WorkspaceTab) {
    switch tabFace(of: tab) {
    case .terminal(let terminal): window.makeFirstResponder(terminal.focusTarget)
    case .harness(let host): host.focus(in: window)
    case nil: window.makeFirstResponder(nil)
    }
  }
}
