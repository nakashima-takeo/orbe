import Foundation

/// 1 会話の `(tabCwd, workspaceRootPath, workspaceId)` に束縛し、呼び出しごとに最新の設定スナップショットと
/// 拡張カタログを同期評価する `HarnessContextProvider` 実装。字句規約に違反する名前は走査せずに拒否する。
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
  private var inConnectionScope = false
  private var scopedContext: ScopedContext?

  init(
    tabCwd: String?,
    workspaceRootPath: String,
    workspaceId: UUID,
    userRoot: @escaping () -> URL = { HomeFolder.url },
    configSnapshot: @escaping () -> HarnessConfigSnapshot
  ) {
    self.tabCwd = tabCwd
    self.workspaceRootPath = workspaceRootPath
    self.workspaceId = workspaceId
    self.userRoot = userRoot
    self.configSnapshot = configSnapshot
  }

  convenience init(
    tabCwd: String?,
    workspaceRootPath: String,
    workspaceId: UUID,
    configStore: HarnessConfigStore,
    userRoot: @escaping () -> URL = { HomeFolder.url }
  ) {
    self.init(
      tabCwd: tabCwd,
      workspaceRootPath: workspaceRootPath,
      workspaceId: workspaceId,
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

  func resolveSkill(name: String) -> HarnessSkillResolution {
    guard HarnessIdentifier.isValidSkillName(name) else {
      return .unavailable(reason: HarnessExtensionRuntimeView.invalidSkillNameReason(name))
    }
    switch currentContext().loaded.runtime.resolveSkill(name: name) {
    case .available(let skill): return .available(Self.definition(skill))
    case .unavailable(let reason): return .unavailable(reason: reason)
    }
  }

  /// 役割名だけを走査前に検証し、同じスナップショットで役割、続けてスキルを評価する。
  func resolveRoleForStart(name: String, skillName: String?) -> HarnessStartRoleResolution {
    guard HarnessIdentifier.isValidRoleName(name) else {
      return .roleUnavailable(reason: HarnessExtensionRuntimeView.invalidRoleNameReason(name))
    }
    let runtime = currentContext().loaded.runtime
    let role: HarnessExtensionRuntimeRole
    switch runtime.resolveRoleForStart(name: name) {
    case .available(let resolved): role = resolved
    case .unavailable(let reason): return .roleUnavailable(reason: reason)
    }
    guard let skillName else { return .available(role: Self.definition(role), skill: nil) }
    switch runtime.resolveSkill(name: skillName) {
    case .available(let skill):
      return .available(role: Self.definition(role), skill: Self.definition(skill))
    case .unavailable(let reason):
      return .skillUnavailable(reason: reason)
    }
  }

  func resolveRoleForResume(_ role: HarnessRoleIdentity) -> HarnessRoleResolution {
    guard HarnessIdentifier.isValidRoleName(role.name) else {
      return .unavailable(reason: HarnessExtensionRuntimeView.invalidRoleNameReason(role.name))
    }
    switch currentContext().loaded.runtime.resolveRoleForResume(role) {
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
    .live(
      config: configSnapshot(),
      userRoot: userRoot(),
      repositoryPath: HarnessRepositoryTarget.effectivePath(
        tabCwd: tabCwd, workspaceRootPath: workspaceRootPath),
      workspaceId: workspaceId
    )
  }

  private func currentContext() -> ScopedContext {
    if let scopedContext { return scopedContext }
    let config = configSnapshot()
    let workspaceId = workspaceId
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
      name: skill.name.rawValue, directory: skill.directoryPath, body: skill.body)
  }

  private static func definition(_ role: HarnessExtensionRuntimeRole) -> HarnessRoleDefinition {
    HarnessRoleDefinition(identity: role.identity, instructions: role.instructions)
  }
}
