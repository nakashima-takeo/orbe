import AppKit

extension WindowController {
  func showTabAddMenu() {
    guard model.overlay == .none, let tab = activeTab else { return }
    let menu = TabAddMenuModel(workspaceId: current.id, tabId: tab.id)
    menu.onLaunch = { [weak self] option in
      self?.dismissPalette()
      self?.launchGUIAgent(option)
    }
    menu.onShell = { [weak self] in
      self?.dismissPalette()
      self?.session.newTab()
    }
    menu.onResumeSession = { [weak self] in self?.showClosedAgentsPalette() }
    menu.onSetDefault = { [weak self] agent in
      self?.session.setDefaultAgent(agent.command)
      self?.reloadTabAddMenu()
    }
    menu.onDismiss = { [weak self] in self?.dismissPalette() }
    model.tabAddMenu = menu
    model.overlay = .tabAddMenu
    reloadTabAddMenu()
    refreshTabAddMenuClosedAgents()
    menu.focus()
    reconfirmFocusNextTick()
  }

  func reloadTabAddMenu() {
    let state = session.resolveGUIAgentState(in: current)
    model.tabAddMenu?.setAgents(state.options, defaultCommand: state.defaultCommand)
  }

  func refreshTabAddMenuClosedAgents() {
    guard model.overlay == .tabAddMenu else { return }
    model.tabAddMenu?.setCanResumeSession(session.closedAgentItems()?.isEmpty == false)
  }

  func dismissTabAddMenuIfDetached() {
    guard let menu = model.tabAddMenu else { return }
    if menu.workspaceId != current.id || menu.tabId != activeTab?.id { dismissPalette() }
  }
}
