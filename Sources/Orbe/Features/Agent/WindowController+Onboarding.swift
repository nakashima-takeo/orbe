import Foundation

extension WindowController {
  func showOnboardingIfNeeded() {
    guard agentLauncher.needsInitialPluginSetup else { return }
    agentLauncher.refreshDetection()
    let m = OnboardingModel()
    m.detecting = !agentLauncher.hasResolvedCatalog
    m.setCommands(agentLauncher.detectedCommands)
    m.onBegin = { [weak self] in self?.beginOnboardingInstall() }
    model.onboarding = m
    model.overlay = .onboarding
    m.focus()
  }

  private func beginOnboardingInstall() {
    guard let onboarding = model.onboarding else { return }
    let commands = onboarding.agentCommands
    guard commands.indices.contains(onboarding.selected),
      agentLauncher.beginInitialPluginSetup(
        commands: commands,
        onEvent: { [weak self] in self?.updateOnboardingStatus($0) },
        onComplete: { [weak self] in
          DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.dismissOnboarding()
          }
        })
    else {
      dismissOnboarding()
      return
    }
    session.applySetting(
      SettingChange(SettingKeys.defaultAgent, commands[onboarding.selected]), scope: .global)
    onboarding.beginInstalling()
  }

  private func updateOnboardingStatus(_ event: AgentPluginInstaller.Event) {
    switch event {
    case .start(let cli): model.onboarding?.setStatus(cli, .installing)
    case .done(let cli, let ok): model.onboarding?.setStatus(cli, ok ? .done : .failed)
    case .skip(let cli): model.onboarding?.setStatus(cli, .skipped)
    }
  }

  private func dismissOnboarding() {
    guard model.overlay == .onboarding else { return }
    dismissPalette()
  }
}
