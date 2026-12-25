import AppKit

extension WindowController {
  func showTabAddMenu() {
    guard model.overlay == .none, let tab = activeTab else { return }
    let menu = TabAddMenuModel(workspaceId: current.id, tabId: tab.id)
    menu.onLaunch = { [weak self] option in
      guard let self else { return }
      self.dismissPalette()
      self.launchGUIAgent(option, env: self.agentLauncher.launchEnvironment)
    }
    menu.onShell = { [weak self] in
      self?.dismissPalette()
      self?.newTab()
    }
    menu.onResumeSession = { [weak self] in self?.showClosedAgentsPalette() }
    menu.onSetDefault = { [weak self] agent in
      self?.setDefaultAgent(agent.command)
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
    let state = resolveGUIAgentState(in: current)
    model.tabAddMenu?.setAgents(state.options, defaultCommand: state.defaultCommand)
  }

  func refreshTabAddMenuClosedAgents() {
    guard model.overlay == .tabAddMenu else { return }
    model.tabAddMenu?.setCanResumeSession(!currentClosedAgentItems().isEmpty)
  }

  func dismissTabAddMenuIfDetached() {
    guard let menu = model.tabAddMenu else { return }
    if menu.workspaceId != current.id || menu.tabId != activeTab?.id { dismissPalette() }
  }
}
