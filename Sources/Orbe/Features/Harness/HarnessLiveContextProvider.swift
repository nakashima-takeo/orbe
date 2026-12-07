import Foundation

/// 1 会話の `(tabCwd, workspaceRootPath, workspaceId)` に束縛し、呼び出しごとに最新の設定スナップショットと
/// カタログを同期評価する `HarnessContextProvider` 実装。
@MainActor
final class HarnessLiveContextProvider: HarnessContextProvider {
  private let tabCwd: String?
  private let workspaceRootPath: String
  private let workspaceId: UUID
  private let userRoot: () -> URL
  private let configSnapshot: () -> HarnessConfigSnapshot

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

  func resolveSkill(name: String, callerRole: HarnessRoleIdentity?) -> HarnessSkillResolution {
    loadRuntime().resolveSkill(name: name, callerRole: callerRole)
  }

  func resolveRoleForStart(
    name: String,
    skillName: String?,
    callerRole: HarnessRoleIdentity?
  ) -> HarnessStartRoleResolution {
    loadRuntime().resolveRoleForStart(name: name, skillName: skillName, callerRole: callerRole)
  }

  func resolveRoleForResume(
    _ role: HarnessRoleIdentity,
    callerRole: HarnessRoleIdentity?
  ) -> HarnessRoleResolution {
    loadRuntime().resolveRoleForResume(role, callerRole: callerRole)
  }

  func composeSystemPrompt(kind: HarnessAgentKind, role: HarnessRoleDefinition?) -> String {
    HarnessPromptComposer.composeForRuntime(
      kind: kind,
      role: role,
      tabCwd: tabCwd,
      workspaceRootPath: workspaceRootPath,
      workspaceId: workspaceId,
      userRoot: userRoot(),
      config: configSnapshot()
    ).text
  }

  private func loadRuntime() -> HarnessCatalogRuntimeView {
    let effectivePath = HarnessRepositoryTarget.effectivePath(
      tabCwd: tabCwd,
      workspaceRootPath: workspaceRootPath
    )
    return HarnessCatalogLoader.load(
      userRoot: userRoot(),
      repositoryPath: effectivePath,
      workspaceId: workspaceId,
      config: configSnapshot()
    ).runtime
  }
}
