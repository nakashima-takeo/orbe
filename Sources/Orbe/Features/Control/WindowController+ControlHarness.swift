import Darwin
import Foundation

/// ハーネスの 8 動詞の domain 側。読取は明示の `dir` の実在 → workspace → 設定 DB の順に検証してから統一カタログを静的に読み、
/// 書込は workspace → 終了中 → 設定 DB の順に検証して `HarnessConfigStore` の書き込み口へ渡す（永続化・変更通知・実行経路への
/// 反映はストアが行う）。リポジトリを探すパスが実在ディレクトリでなければ、親ディレクトリの `.git` へ遡上させずに未解決として読む。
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
        var json: [String: Any] = [
          "ok": true, "revoked": true, "scope": HarnessControlJSON.scope(scope),
        ]
        json["stillTrustedScope"] = HarnessRepositoryTrustRevocation.stillTrustedScope(
          forPath: path, revoked: scope, remainingTrusted: trusted.subtracting([scope])
        ).map(HarnessControlJSON.scope)
        return .success(json)
      case .notTrusted(let resolved):
        var json: [String: Any] = ["ok": true, "revoked": false]
        json["scope"] = resolved.map(HarnessControlJSON.scope)
        return .success(json)
      }
    }
  }

  /// ジョブの定義のロールとスキルを確かめる、workspace の実行用カタログ。workspace が無ければ nil。
  func harnessRuntimeCatalog(workspaceId: UUID) -> HarnessExtensionRuntimeView? {
    try? harnessInspection(workspaceId: workspaceId, dir: nil, requiresConfig: false).get()
      .catalog.runtime
  }

  // MARK: - 共通

  private func harnessWorkspace(_ id: UUID?) -> Workspace? {
    guard let id else { return current }
    return workspaces.first { $0.id == id }
  }

  private func harnessInspection(workspaceId: UUID?, dir: String?, requiresConfig: Bool)
    -> Result<HarnessControlInspection, ControlError>
  {
    if let dir, !Self.isExistingDirectory(dir) {
      return .failure(
        ControlError(code: -32602, message: "invalid dir: not an existing directory: \(dir)"))
    }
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
        dir != nil || Self.isExistingDirectory(path)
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

  /// 書込の共通の検証（workspace → 終了中 → 設定 DB）。`body` は対象 workspace（グローバルは `nil`）を受けて書き、
  /// 応答に足すキーを返す。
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

  /// シンボリックリンクを辿った先が実在するディレクトリか。
  private static func isExistingDirectory(_ path: String) -> Bool {
    var st = stat()
    return stat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
  }
}
