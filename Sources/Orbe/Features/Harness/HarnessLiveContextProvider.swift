import Foundation

/// 1 会話の `(tabCwd, workspaceRootPath, workspaceId)` に束縛し、呼び出しごとに最新の設定スナップショットと
/// カタログを同期評価する `HarnessContextProvider` 実装。
@MainActor
final class HarnessLiveContextProvider: HarnessContextProvider {
  private struct ScopedContext {
    let config: HarnessConfigSnapshot
    let loaded: HarnessCatalogLoader.RuntimeLoadResult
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

  func resolveSkill(name: String, callerRole: HarnessRoleIdentity?) -> HarnessSkillResolution {
    if callerRole == nil, !HarnessCatalogIdentifier.isValidSkillName(name) {
      let safe = HarnessCatalogDiagnostic.safeLabel(name)
      return .unavailable(reason: "スキル「\(safe)」は利用できません。")
    }
    return currentContext().loaded.runtime.resolveSkill(name: name, callerRole: callerRole)
  }

  func resolveRoleForStart(
    name: String,
    skillName: String?,
    callerRole: HarnessRoleIdentity?
  ) -> HarnessStartRoleResolution {
    currentContext().loaded.runtime.resolveRoleForStart(
      name: name, skillName: skillName, callerRole: callerRole)
  }

  func resolveRoleForResume(
    _ role: HarnessRoleIdentity,
    callerRole: HarnessRoleIdentity?
  ) -> HarnessRoleResolution {
    currentContext().loaded.runtime.resolveRoleForResume(role, callerRole: callerRole)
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

  private func currentContext() -> ScopedContext {
    if let scopedContext { return scopedContext }
    let config = configSnapshot()
    let effectivePath = HarnessRepositoryTarget.effectivePath(
      tabCwd: tabCwd,
      workspaceRootPath: workspaceRootPath
    )
    let loaded = HarnessCatalogLoader.loadRuntime(
      userRoot: userRoot(),
      repositoryPath: effectivePath,
      workspaceId: workspaceId,
      config: config
    )
    let context = ScopedContext(config: config, loaded: loaded)
    if inConnectionScope {
      scopedContext = context
    }
    return context
  }
}
