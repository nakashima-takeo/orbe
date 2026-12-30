import Foundation

extension WindowController {
  func launchDefaultAgent() {
    guard let option = session.resolveGUIAgentState(in: current).defaultOption else {
      showAgentPalette()
      return
    }
    launchGUIAgent(option)
  }

  func launchGUIAgent(_ option: AgentLaunchOption) {
    switch option {
    case .cli(let agent):
      session.launchAgent(agent)
    case .harness:
      session.launchHarnessTab(workspaceIndex: activeWorkspace, cwd: nil, firstInput: nil)
    }
  }

  func showAgentPalette() {
    agentLauncher.refreshDetection()
    if model.overlay == .agentPalette {
      model.agentPalette?.focus()
      return
    }
    let p = AgentPaletteModel(localization: localization)
    p.onLaunch = { [weak self] option in
      self?.dismissAgentPalette()
      self?.launchGUIAgent(option)
    }
    p.onSetDefault = { [weak self] option in
      self?.session.setDefaultAgent(option.command)
      self?.reloadAgentPalette()
    }
    p.onDismiss = { [weak self] in self?.dismissAgentPalette() }
    model.agentPalette = p
    model.overlay = .agentPalette
    reloadAgentPalette()
    p.focus()
  }

  func agentDetectionDidFinish(_ commands: [String]) {
    if let onboarding = model.onboarding, onboarding.phase == .select {
      onboarding.setCommands(commands)
      onboarding.detecting = false
    }
    reloadAgentPalette()
    model.settingsPalette?.updateDetectedAgents(
      commands, hasResolved: agentLauncher.hasResolvedCatalog)
    MainActor.assumeIsolated {
      harnessRuntime.installMissingAdapters(
        forDetected: Set(commands.compactMap(HarnessAgentKind.init(rawValue:))))
    }
  }

  private func reloadAgentPalette() {
    guard let palette = model.agentPalette else { return }
    let state = session.resolveGUIAgentState(in: current)
    palette.setAgents(
      state.options, defaultCommand: state.defaultCommand, isDetecting: state.isDetecting)
  }

  private func dismissAgentPalette() {
    guard model.overlay == .agentPalette else { return }
    dismissPalette()
  }
}
