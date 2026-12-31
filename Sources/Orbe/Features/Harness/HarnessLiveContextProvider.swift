import Foundation

@MainActor
final class HarnessLiveContextProvider: HarnessContextProvider {
  private struct ScopedContext {
    let config: HarnessConfigSnapshot
    let loaded: HarnessExtensionRuntimeLoadResult
  }

  private let tabCwd: String?
  private let workspaceRootPath: String
  private let workspaceId: UUID
  private let userRoot: () -> URL
  private let configSnapshot: () -> HarnessConfigSnapshot
  private let pluginPackageUsage: HarnessPluginPackageUsage
  private var pluginPackageLeases: [HarnessPluginPackage: HarnessPluginPackageLease] = [:]
  private var inConnectionScope = false
  private var scopedContext: ScopedContext?

  init(
    tabCwd: String?,
    workspaceRootPath: String,
    workspaceId: UUID,
    pluginPackageUsage: HarnessPluginPackageUsage = HarnessPluginPackageUsage(),
    userRoot: @escaping () -> URL = { HomeFolder.url },
    configSnapshot: @escaping () -> HarnessConfigSnapshot
  ) {
    self.tabCwd = tabCwd
    self.workspaceRootPath = workspaceRootPath
    self.workspaceId = workspaceId
    self.pluginPackageUsage = pluginPackageUsage
    self.userRoot = userRoot
    self.configSnapshot = configSnapshot
  }

  convenience init(
    tabCwd: String?,
    workspaceRootPath: String,
    workspaceId: UUID,
    configStore: HarnessConfigStore,
    pluginPackageUsage: HarnessPluginPackageUsage = HarnessPluginPackageUsage(),
    userRoot: @escaping () -> URL = { HomeFolder.url }
  ) {
    self.init(
      tabCwd: tabCwd,
      workspaceRootPath: workspaceRootPath,
      workspaceId: workspaceId,
      pluginPackageUsage: pluginPackageUsage,
      userRoot: userRoot,
      configSnapshot: { configStore.snapshot() }
    )
  }

  func withConnectionContext<T>(_ body: () throws -> T) rethrows -> T {
    let ownsScope = !inConnectionScope
    if ownsScope { inConnectionScope = true }
    defer {
      if ownsScope {
        inConnectionScope = false
        scopedContext = nil
      }
    }
    return try body()
  }

  func isTrusted(_ target: HarnessRepositoryTarget) -> Bool {
    configSnapshot().trustBasis(of: target) != nil
  }

  func resolveSkill(name: String) -> HarnessSkillResolution {
    guard HarnessIdentifier.isValidSkillName(name) else {
      return .unavailable(reason: HarnessExtensionRuntimeView.invalidSkillNameReason(name))
    }
    switch currentContext().loaded.runtime.resolveSkill(name: name) {
    case .available(let skill): return .available(Self.definition(skill))
    case .unavailable(let reason): return .unavailable(reason: reason)
    }
  }

  func resolveAgentForStart(name: String, skillName: String?) -> HarnessStartAgentResolution {
    guard HarnessIdentifier.isValidAgentName(name) else {
      return .agentUnavailable(reason: HarnessExtensionRuntimeView.invalidAgentNameReason(name))
    }
    let runtime = currentContext().loaded.runtime
    let agent: HarnessExtensionRuntimeAgent
    switch runtime.resolveAgentForStart(name: name) {
    case .available(let resolved): agent = resolved
    case .unavailable(let reason): return .agentUnavailable(reason: reason)
    }
    guard let skillName else { return .available(agent: Self.definition(agent), skill: nil) }
    switch runtime.resolveSkill(name: skillName) {
    case .available(let skill):
      return .available(agent: Self.definition(agent), skill: Self.definition(skill))
    case .unavailable(let reason):
      return .skillUnavailable(reason: reason)
    }
  }

  func resolveAgentForResume(_ agent: HarnessAgentIdentity) -> HarnessAgentResolution {
    guard HarnessIdentifier.isValidAgentName(agent.name) else {
      return .unavailable(reason: HarnessExtensionRuntimeView.invalidAgentNameReason(agent.name))
    }
    switch currentContext().loaded.runtime.resolveAgentForResume(agent) {
    case .available(let resolved): return .available(Self.definition(resolved))
    case .unavailable(let reason): return .unavailable(reason: reason)
    }
  }

  func composeSystemPrompt(kind: HarnessAgentKind, session: HarnessPromptSessionContext) -> String {
    let current = currentContext()
    return HarnessPromptComposer.composeForRuntime(
      kind: kind,
      session: session,
      workspaceId: workspaceId,
      preloaded: current.loaded,
      config: current.config
    ).text
  }

  func resolveMCPServers(searchPATH: String?) -> HarnessResolvedMCPServers {
    currentContext().loaded.runtime.resolveMCPServers(searchPATH: searchPATH)
  }

  func captureHookResolutionSource() -> HarnessHookResolutionSource {
    let config = configSnapshot()
    return .live(
      config: config,
      userRoot: userRoot(),
      repositoryPath: HarnessRepositoryTarget.effectivePath(
        tabCwd: tabCwd, workspaceRootPath: workspaceRootPath),
      workspaceId: workspaceId,
      pluginPackages: pluginPackageUsage.lease(
        config.enabledPluginPackages(workspaceId: workspaceId))
    )
  }

  private func currentContext() -> ScopedContext {
    if let scopedContext { return scopedContext }
    let config = configSnapshot()
    let workspaceId = workspaceId
    for package in config.enabledPluginPackages(workspaceId: workspaceId)
    where pluginPackageLeases[package] == nil {
      pluginPackageLeases[package] = pluginPackageUsage.lease([package])
    }
    let loaded = HarnessExtensionCatalogLoader.loadRuntime(
      userRoot: userRoot(),
      repositoryPath: HarnessRepositoryTarget.effectivePath(
        tabCwd: tabCwd, workspaceRootPath: workspaceRootPath),
      policyForTarget: { config.extensionCatalogPolicy(target: $0, workspaceId: workspaceId) }
    )
    let context = ScopedContext(config: config, loaded: loaded)
    if inConnectionScope {
      scopedContext = context
    }
    return context
  }

  private static func definition(_ skill: HarnessExtensionRuntimeSkill) -> HarnessSkillDefinition {
    HarnessSkillDefinition(
      name: skill.name.rawValue, directory: skill.directoryPath,
      plugin: skill.plugin, body: skill.body)
  }

  private static func definition(_ agent: HarnessExtensionRuntimeAgent) -> HarnessAgentDefinition {
    HarnessAgentDefinition(
      identity: agent.identity, plugin: agent.plugin, instructions: agent.instructions)
  }
}
