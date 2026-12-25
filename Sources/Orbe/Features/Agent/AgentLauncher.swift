import AppKit

private struct MaterializedPlugin {
  let dir: URL
  let name: String
  let digest: String
}

final class AgentLauncher {
  weak var appModel: AppShellModel?
  var localization = LocalizationStore(language: .systemDefault)
  var onLaunch: ((AgentLaunchOption, [String: String]) -> Void)?
  var onDismissPalette: (() -> Void)?
  var effectiveSettings: () -> EffectiveSettings = { EffectiveSettings(SettingsLayer()) }
  var onSetDefault: ((String) -> Void)?
  var onSetGlobalDefault: ((String) -> Void)?
  var onDetect: (([String]) -> Void)?
  var registersPlugin = !StateDir.isIsolated

  private let catalog = AgentCatalog()
  private var installProc: Process?
  private var materializedPlugin: MaterializedPlugin?
  private var attemptedPluginSyncCommands: Set<String> = []

  init() {
    catalog.onChange = { [weak self] in self?.reloadPalettes() }
    catalog.onResolved = { [weak self] in self?.handleResolved() }
    catalog.refresh()
  }

  func launchDefault() {
    guard let agent = resolvedDefault() else {
      showPalette()
      return
    }
    launch(agent)
  }

  func showPalette() {
    catalog.refresh()
    guard let appModel else { return }
    if appModel.overlay == .agentPalette {
      appModel.agentPalette?.focus()
      return
    }
    let p = AgentPaletteModel(localization: localization)
    p.onLaunch = { [weak self] agent in
      self?.dismissPalette()
      self?.launch(agent)
    }
    p.onSetDefault = { [weak self] agent in
      self?.onSetDefault?(agent.command)
      self?.reloadPalette()
    }
    p.onDismiss = { [weak self] in self?.dismissPalette() }
    appModel.agentPalette = p
    appModel.overlay = .agentPalette
    reloadPalette()
    p.focus()
  }

  var hasResolvedCatalog: Bool { catalog.hasResolved }

  var detectedCommands: [String] { catalog.agents.map(\.command) }

  var detectedAgents: [AgentCLI] { catalog.agents }

  static func isInitialCLIDetectionPending(
    hasResolvedCatalog: Bool,
    hasCLI: Bool,
    configuredDefault: String?
  ) -> Bool {
    !hasResolvedCatalog && !hasCLI && configuredDefault != AgentLaunchOption.harnessCommand
  }

  static func resolveGUIState(
    detected: [AgentCLI],
    settings: EffectiveSettings,
    hasResolvedCatalog: Bool
  ) -> AgentLaunchResolution {
    let options =
      AgentCatalog.availableAgents(detected: detected, settings: settings)
      .map(AgentLaunchOption.cli) + [.harness]
    let configuredDefault = settings[SettingKeys.defaultAgent]
    let isDetecting = isInitialCLIDetectionPending(
      hasResolvedCatalog: hasResolvedCatalog,
      hasCLI: options.contains(where: \.isCLI),
      configuredDefault: configuredDefault
    )
    let defaultOption: AgentLaunchOption?
    if isDetecting {
      defaultOption = nil
    } else if let command = resolveDefault(
      configured: configuredDefault, available: options.map(\.command))
    {
      defaultOption = options.first { $0.command == command }
    } else {
      defaultOption = nil
    }
    return AgentLaunchResolution(
      options: options,
      defaultOption: defaultOption,
      isDetecting: isDetecting
    )
  }

  var launchEnvironment: [String: String] { ["PATH": ShellPATH.shared.value()] }

  static func resolveDefault(configured: String?, available: [String]) -> String? {
    available.first(where: { $0 == configured }) ?? available.first
  }

  var guiState: AgentLaunchResolution {
    Self.resolveGUIState(
      detected: catalog.agents,
      settings: effectiveSettings(),
      hasResolvedCatalog: catalog.hasResolved
    )
  }

  var resolvedDefaultCommand: String? {
    guiState.defaultCommand
  }

  private func resolvedDefault() -> AgentLaunchOption? {
    guiState.defaultOption
  }

  private func launch(_ option: AgentLaunchOption) {
    onLaunch?(option, launchEnvironment)
  }

  func syncAgentPluginOnLaunch() {
    guard registersPlugin, let dir = AgentPluginInstaller.materializeStablePlugin() else {
      materializedPlugin = nil
      attemptedPluginSyncCommands.removeAll()
      return
    }
    attemptedPluginSyncCommands.removeAll()
    guard let name = AgentPluginInstaller.pluginName(in: dir),
      let digest = AgentPluginInstaller.digest(of: dir)
    else {
      materializedPlugin = nil
      return
    }
    materializedPlugin = MaterializedPlugin(dir: dir, name: name, digest: digest)
    if catalog.hasResolved {
      syncRegisteredPluginsIfNeeded()
    }
  }

  private func syncRegisteredPluginsIfNeeded() {
    guard registersPlugin,
      appModel?.onboarding == nil,
      installProc == nil,
      catalog.hasResolved,
      let plugin = materializedPlugin
    else { return }
    let state = AppStatePersistence.load()
    guard state?.agentPluginsInstalled == true else { return }
    let registered = state?.registeredAgentPluginDigests ?? [:]
    let targets = catalog.agents.map(\.command).filter { cli in
      registered[cli] != plugin.digest && !attemptedPluginSyncCommands.contains(cli)
    }
    guard !targets.isEmpty else { return }
    attemptedPluginSyncCommands.formUnion(targets)
    let targetSet = Set(targets)
    let digest = plugin.digest
    var succeeded: [String] = []
    installProc = AgentPluginInstaller.run(
      pluginDir: plugin.dir, pluginName: plugin.name, commands: targets,
      shellPATH: catalog.resolvedPATH,
      onEvent: { event in
        if case .done(let cli, true) = event, targetSet.contains(cli) {
          succeeded.append(cli)
        }
      },
      onComplete: { [weak self] in
        if !succeeded.isEmpty {
          AppStatePersistence.update { state in
            var digests = state.registeredAgentPluginDigests ?? [:]
            for cli in succeeded {
              digests[cli] = digest
            }
            state.registeredAgentPluginDigests = digests
          }
        }
        self?.installProc = nil
        self?.syncRegisteredPluginsIfNeeded()
      })
  }

  func showOnboardingIfNeeded() {
    guard registersPlugin, let appModel,
      AppStatePersistence.load()?.agentPluginsInstalled != true,
      AgentPluginInstaller.bundledPluginDir != nil
    else { return }
    catalog.refresh()
    let m = OnboardingModel()
    m.detecting = !catalog.hasResolved
    m.setCommands(catalog.agents.map(\.command))
    m.onBegin = { [weak self] in self?.beginOnboardingInstall() }
    appModel.onboarding = m
    appModel.overlay = .onboarding
    m.focus()
  }

  private func beginOnboardingInstall() {
    guard let model = appModel?.onboarding else { return }
    let commands = model.agentCommands
    let selectedCommand =
      commands.indices.contains(model.selected) ? commands[model.selected] : nil
    guard let selectedCommand, let plugin = materializedPlugin else {
      dismissOnboarding()
      return
    }
    onSetGlobalDefault?(selectedCommand)
    model.beginInstalling()
    let shellPATH =
      catalog.resolvedPATH.isEmpty ? ShellPATH.shared.value() : catalog.resolvedPATH
    let commandSet = Set(commands)
    var succeeded: [String] = []
    installProc = AgentPluginInstaller.run(
      pluginDir: plugin.dir, pluginName: plugin.name, commands: commands,
      shellPATH: shellPATH,
      onEvent: { [weak self] event in
        switch event {
        case .start(let cli): self?.appModel?.onboarding?.setStatus(cli, .installing)
        case .done(let cli, let ok):
          if ok, commandSet.contains(cli) {
            succeeded.append(cli)
          }
          self?.appModel?.onboarding?.setStatus(cli, ok ? .done : .failed)
        case .skip(let cli): self?.appModel?.onboarding?.setStatus(cli, .skipped)
        }
      },
      onComplete: { [weak self] in
        self?.completeOnboarding(digest: plugin.digest, succeededCommands: succeeded)
      })
  }

  private func completeOnboarding(digest: String, succeededCommands: [String]) {
    installProc = nil
    if let model = appModel?.onboarding, model.hasInstalls, !model.hasFailures {
      AppStatePersistence.update { state in
        state.agentPluginsInstalled = true
        var digests = state.registeredAgentPluginDigests ?? [:]
        for cli in succeededCommands {
          digests[cli] = digest
        }
        state.registeredAgentPluginDigests = digests
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
      self?.dismissOnboarding()
    }
  }

  private func dismissOnboarding() {
    let owned = appModel?.overlay == .onboarding
    appModel?.onboarding = nil
    if owned {
      appModel?.overlay = .none
      onDismissPalette?()
    }
    syncRegisteredPluginsIfNeeded()
  }

  func resumeSpawn(
    for session: AgentSession, customCommand: String? = nil
  ) -> (command: String, env: [String: String])? {
    let env = launchEnvironment
    guard let sessionId = session.sessionId else { return nil }
    let agent: ResolvedAgent
    if let customCommand {
      agent = ResolvedAgent(
        command: session.command,
        source: .custom(command: customCommand, detectedPath: nil))
    } else if let detectedPath = AgentCatalog.resolve(in: env["PATH"] ?? "").first(where: {
      $0.command == session.command
    })?.path {
      agent = ResolvedAgent(command: session.command, source: .detected(path: detectedPath))
    } else {
      return nil
    }
    guard let command = AgentCatalog.resumeCommand(agent, sessionId: sessionId) else { return nil }
    return (command, env)
  }

  private func handleResolved() {
    if let m = appModel?.onboarding, m.phase == .select {
      m.setCommands(catalog.agents.map(\.command))
      m.detecting = false
    }
    reloadPalettes()
    onDetect?(detectedCommands)
    syncRegisteredPluginsIfNeeded()
  }

  private func reloadPalettes() {
    reloadPalette()
    appModel?.settingsPalette?.updateDetectedAgents(
      catalog.agents.map(\.command), hasResolved: catalog.hasResolved)
  }

  private func reloadPalette() {
    guard let palette = appModel?.agentPalette else { return }
    let state = guiState
    palette.setAgents(
      state.options, defaultCommand: state.defaultCommand, isDetecting: state.isDetecting)
  }

  private func dismissPalette() {
    appModel?.overlay = .none
    appModel?.agentPalette = nil
    onDismissPalette?()
  }
}
