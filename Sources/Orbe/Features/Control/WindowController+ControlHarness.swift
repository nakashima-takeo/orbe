import Foundation

extension WindowController {
  func controlHarnessStatus(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError> {
    harnessInspection(workspaceId: workspaceId, dir: dir, requiresConfig: false)
      .map { HarnessControlJSON.status($0) }
  }

  func controlHarnessPluginList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError> {
    harnessInspection(workspaceId: workspaceId, dir: dir, requiresConfig: true)
      .map { HarnessControlJSON.pluginList($0) }
  }

  func controlHarnessRoleList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError> {
    harnessInspection(workspaceId: workspaceId, dir: dir, requiresConfig: true)
      .map { HarnessControlJSON.roleList($0) }
  }

  func controlHarnessPriorityList(workspaceId: UUID?, dir: String?) -> Result<Any, ControlError> {
    harnessInspection(workspaceId: workspaceId, dir: dir, requiresConfig: true)
      .map { HarnessControlJSON.priorityList($0) }
  }

  func controlHarnessPluginSet(
    plugin: String, enabled: ClearableValue<Bool>, scope: HarnessControlScope
  ) -> Result<Any, ControlError> {
    harnessWrite(scope) { store, workspace in
      switch (workspace, enabled) {
      case (nil, .set(let isEnabled)):
        try store.setPluginEnabled(isEnabled, for: plugin, scope: .global)
      case (nil, .clear):
        try store.setPluginEnabled(true, for: plugin, scope: .global)
      case (let workspace?, .set(let isEnabled)):
        try store.setPluginEnabled(isEnabled, for: plugin, scope: .workspace(workspace))
      case (let workspace?, .clear):
        try store.removeWorkspacePluginOverride(for: plugin, workspaceId: workspace)
      }
      let enablement = store.resolvePluginEnablement(for: plugin, workspaceId: workspace)
      var json = HarnessControlJSON.enablementJSON(enablement)
      if workspace == nil { json["workspaceOverride"] = nil }
      json["plugin"] = plugin
      return json
    }
  }

  func controlHarnessPrioritySet(
    role: String?, chain: ClearableValue<[HarnessFallbackCandidate]>, scope: HarnessControlScope
  ) -> Result<Any, ControlError> {
    harnessWrite(scope) { store, workspace in
      let fallbackScope: HarnessFallbackScope = workspace.map { .workspace($0) } ?? .global
      switch (role, chain, workspace) {
      case (nil, .set(let candidates), _):
        try store.setGlobalFallbackPriority(candidates, scope: fallbackScope)
      case (nil, .clear, nil):
        try store.setGlobalFallbackPriority([], scope: .global)
      case (nil, .clear, let workspace?):
        try store.removeWorkspaceGlobalFallbackPriorityOverride(workspaceId: workspace)
      case (let role?, .set(let candidates), _):
        try store.setRoleFallbackPriority(candidates, for: role, scope: fallbackScope)
      case (let role?, .clear, _):
        try store.removeRoleFallbackPriority(for: role, scope: fallbackScope)
      }
      var json: [String: Any] = [:]
      if let role {
        json["role"] = role
        json["priority"] = HarnessControlJSON.rolePriority(
          store.resolveRoleFallbackPriority(for: role, workspaceId: workspace))
      } else {
        json["priority"] = HarnessControlJSON.globalPriority(
          store.resolveGlobalFallbackPriority(workspaceId: workspace))
      }
      return json
    }
  }

  func controlHarnessTrustList() -> Result<Any, ControlError> {
    MainActor.assumeIsolated {
      let store = harnessConfigStore
      guard store.isAvailable else { return .failure(Self.harnessConfigUnavailable(store)) }
      return .success(
        ["repositories": store.trustedRepositories().map(HarnessControlJSON.trustedRepository)])
    }
  }

  func controlHarnessTrustRevoke(path: String, kind: HarnessRepositoryScopeKind?)
    -> Result<Any, ControlError>
  {
    guard !isTerminatingHarness else { return .failure(ControlServer.applicationTerminating) }
    return MainActor.assumeIsolated {
      let store = harnessConfigStore
      guard store.isAvailable else { return .failure(Self.harnessConfigUnavailable(store)) }
      let trusted = Set(store.trustedRepositories().map(\.scope))
      switch HarnessRepositoryTrustRevocation.resolve(path: path, kind: kind, trusted: trusted) {
      case .ambiguous:
        return .failure(
          ControlError(
            code: -32602,
            message: "ambiguous trust scope for path: specify kind (git or directory)"))
      case .matched(let scope):
        do {
          try store.revokeRepositoryTrust(scope: scope)
        } catch {
          return .failure(Self.harnessConfigFailure(error, store))
        }
        return .success(harnessTrustRevocation(path: path, scope: scope, revoked: true))
      case .notTrusted(let resolved):
        return .success(harnessTrustRevocation(path: path, scope: resolved, revoked: false))
      }
    }
  }

  @MainActor private func harnessTrustRevocation(
    path: String, scope: HarnessRepositoryScope?, revoked: Bool
  ) -> [String: Any] {
    var json: [String: Any] = ["ok": true, "revoked": revoked]
    json["scope"] = scope.map(HarnessControlJSON.scope)
    json["stillTrustedScope"] = HarnessRepositoryTrustRevocation.remainingTrust(
      forPath: path, config: harnessConfigStore.snapshot()
    ).map { HarnessControlJSON.stillTrustedScope($0.scope, basis: $0.basis) }
    return json
  }

  func harnessRuntimeCatalog(workspaceId: UUID) -> HarnessExtensionRuntimeView? {
    try? harnessInspection(workspaceId: workspaceId, dir: nil, requiresConfig: false).get()
      .catalog.runtime
  }

  private func harnessWorkspace(_ id: UUID?) -> Workspace? {
    guard let id else { return current }
    return workspaces.first { $0.id == id }
  }

  private func harnessInspection(workspaceId: UUID?, dir: String?, requiresConfig: Bool)
    -> Result<HarnessControlInspection, ControlError>
  {
    if let rejection = ControlDirectory.rejection("dir", dir) { return .failure(rejection) }
    guard let workspace = harnessWorkspace(workspaceId) else {
      return .failure(ControlError(code: -32004, message: "workspace not found"))
    }
    return MainActor.assumeIsolated {
      let store = harnessConfigStore
      if requiresConfig, !store.isAvailable {
        return .failure(Self.harnessConfigUnavailable(store))
      }
      let config = store.snapshot()
      let path = dir ?? workspace.rootPath
      let target =
        dir != nil || ControlDirectory.exists(path)
        ? HarnessRepositoryTarget.resolve(path: path) : nil
      let policy = config.extensionCatalogPolicy(target: target, workspaceId: workspace.id)
      let userRoot = HomeFolder.url
      let catalog =
        target.map {
          HarnessExtensionCatalogLoader.loadForInspection(
            userRoot: userRoot, repositoryTarget: $0, policy: policy)
        }
        ?? HarnessExtensionCatalogLoader.loadForInspection(
          userRoot: userRoot, unresolvedRepositoryPath: path, policy: policy)
      return .success(
        HarnessControlInspection(
          workspaceId: workspace.id, workspaceName: workspace.name, targetPath: path,
          userRoot: userRoot.path, config: config, catalog: catalog))
    }
  }

  private func harnessWrite(
    _ scope: HarnessControlScope,
    _ body: @MainActor (HarnessConfigStore, UUID?) throws -> [String: Any]
  ) -> Result<Any, ControlError> {
    var workspace: UUID?
    if case .workspace(let id) = scope {
      guard let resolved = harnessWorkspace(id) else {
        return .failure(ControlError(code: -32004, message: "workspace not found"))
      }
      workspace = resolved.id
    }
    guard !isTerminatingHarness else { return .failure(ControlServer.applicationTerminating) }
    return MainActor.assumeIsolated {
      let store = harnessConfigStore
      guard store.isAvailable else { return .failure(Self.harnessConfigUnavailable(store)) }
      do {
        var json = try body(store, workspace)
        json["ok"] = true
        json["scope"] = workspace == nil ? "global" : "workspace"
        json["workspaceId"] = workspace?.uuidString
        return .success(json)
      } catch {
        return .failure(Self.harnessConfigFailure(error, store))
      }
    }
  }

  @MainActor
  private static func harnessConfigUnavailable(_ store: HarnessConfigStore) -> ControlError {
    ControlError(
      code: -32000,
      message:
        "harness config database unavailable: \(store.unavailableReason ?? "unknown reason")")
  }

  @MainActor
  private static func harnessConfigFailure(_ error: Error, _ store: HarnessConfigStore)
    -> ControlError
  {
    guard store.isAvailable else { return harnessConfigUnavailable(store) }
    return ControlError(code: -32000, message: "harness config update failed: \(error)")
  }
}
