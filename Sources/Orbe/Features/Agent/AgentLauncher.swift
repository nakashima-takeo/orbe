import Foundation

private struct MaterializedPlugin {
  let dir: URL
  let name: String
  let digest: String
}

final class AgentLauncher {
  var onDetect: (([String]) -> Void)?
  var registersPlugin = !StateDir.isIsolated

  private let catalog = AgentCatalog()
  private var installProc: Process?
  private var materializedPlugin: MaterializedPlugin?
  private var attemptedPluginSyncCommands: Set<String> = []
  private var isCheckingAgyVersion = false
  private var checkedAgyPath: String?

  init() {
    catalog.onResolved = { [weak self] in self?.detectionDidFinish() }
    catalog.refresh()
  }

  func refreshDetection() { catalog.refresh() }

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
          AppStatePersistence.update { $0.recordAgentPluginDigest(digest, for: succeeded) }
        }
        self?.installProc = nil
        self?.syncRegisteredPluginsIfNeeded()
      })
  }

  var needsInitialPluginSetup: Bool {
    registersPlugin
      && AppStatePersistence.load()?.agentPluginsInstalled != true
      && AgentPluginInstaller.bundledPluginDir != nil
  }

  func beginInitialPluginSetup(
    commands: [String],
    onEvent: @escaping (AgentPluginInstaller.Event) -> Void,
    onComplete: @escaping () -> Void
  ) -> Bool {
    guard let plugin = materializedPlugin else { return false }
    let shellPATH =
      catalog.resolvedPATH.isEmpty ? ShellPATH.shared.value() : catalog.resolvedPATH
    var results: [String: Bool] = [:]
    installProc = AgentPluginInstaller.run(
      pluginDir: plugin.dir, pluginName: plugin.name, commands: commands,
      shellPATH: shellPATH,
      onEvent: { event in
        if case .done(let cli, let ok) = event { results[cli] = ok }
        onEvent(event)
      },
      onComplete: { [weak self] in
        guard let self else { return }
        installProc = nil
        let installed = commands.filter { results[$0] == true }
        let hasFailure = commands.contains { results[$0] == false }
        if !installed.isEmpty, !hasFailure {
          AppStatePersistence.update { state in
            state.agentPluginsInstalled = true
            state.recordAgentPluginDigest(plugin.digest, for: installed)
          }
        }
        onComplete()
        syncRegisteredPluginsIfNeeded()
      })
    return true
  }

  func resumeSpawn(
    for session: AgentSession, in folder: String, customCommand: String? = nil,
    firstInput: String? = nil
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
    guard
      let command = AgentCatalog.resumeCommand(
        agent, sessionId: sessionId, trusting: folderToTrust(for: agent, startingIn: folder),
        firstInput: firstInput)
    else { return nil }
    return (command, env)
  }

  func folderToTrust(for agent: ResolvedAgent, startingIn folder: String) -> String? {
    guard case .detected(let path) = agent.source,
      AgentCatalog.profile(agent.command)?.trustArguments != nil,
      AppStatePersistence.load()?.verifiedAgyPath == path
    else { return nil }
    return AgyWorktreeTrust.folderToTrust(
      startingIn: folder, settings: AgentRecordRoots.current().agySettingsURL)
  }

  private func detectionDidFinish() {
    onDetect?(detectedCommands)
    syncRegisteredPluginsIfNeeded()
    checkAgyVersionIfNeeded()
  }

  private var detectedAgyPath: String? {
    catalog.agents.first { AgentCatalog.profile($0.command)?.trustArguments != nil }?.path
  }

  private func checkAgyVersionIfNeeded() {
    guard !isCheckingAgyVersion, let path = detectedAgyPath, path != checkedAgyPath else { return }
    isCheckingAgyVersion = true
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = catalog.resolvedPATH
    let process = BackgroundProcess(
      BackgroundProcess.Spec(
        executable: path, arguments: ["--version"], environment: environment,
        directory: FileManager.default.temporaryDirectory.path, elapsedLimit: 10,
        stdout: .init(limit: 4_096, overflowStops: true),
        stderr: .init(limit: 4_096, overflowStops: false)))
    process.start { [weak self] outcome in
      DispatchQueue.main.async { self?.agyVersionCheckDidFinish(path, outcome) }
    }
  }

  private func agyVersionCheckDidFinish(_ path: String, _ outcome: BackgroundProcess.Outcome) {
    isCheckingAgyVersion = false
    if outcome.ending == .exited(0),
      let isSupported = AgyWorktreeTrust.isSupported(versionOutput: outcome.stdout.data)
    {
      let verified = isSupported ? path : nil
      checkedAgyPath = verified
      if AppStatePersistence.load()?.verifiedAgyPath != verified {
        AppStatePersistence.update { $0.verifiedAgyPath = verified }
      }
    }
    if detectedAgyPath != path { checkAgyVersionIfNeeded() }
  }
}

extension AppStateFile {
  fileprivate mutating func recordAgentPluginDigest(_ digest: String, for commands: [String]) {
    var digests = registeredAgentPluginDigests ?? [:]
    for command in commands { digests[command] = digest }
    registeredAgentPluginDigests = digests
  }
}
