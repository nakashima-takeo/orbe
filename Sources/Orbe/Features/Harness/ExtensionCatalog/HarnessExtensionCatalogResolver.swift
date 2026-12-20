import Foundation

struct HarnessExtensionCatalog: Equatable, Sendable {
  let full: HarnessExtensionCatalogView
  let runtime: HarnessExtensionRuntimeView
}

/// 読込結果からプラグイン有効化フィルタと 2 層合成を行い、設定確認用の全件ビューと実行用ビューを構築する。
enum HarnessExtensionCatalogResolver {
  typealias LoadedLayers = HarnessExtensionCatalogLoader.LoadedLayers

  static func catalog(_ layers: LoadedLayers) -> HarnessExtensionCatalog {
    HarnessExtensionCatalog(full: fullView(layers), runtime: runtimeView(layers))
  }

  /// 信頼済みリポジトリ層の同名要素がある場合の 2 層関係。`overrides` は上書きが成立しているか。
  static func overrideStatuses(
    repositoryExists: Bool, userExists: Bool, isTrusted: Bool, overrides: Bool
  ) -> (repository: HarnessExtensionOverrideStatus, user: HarnessExtensionOverrideStatus) {
    guard repositoryExists, userExists else { return (.none, .none) }
    guard isTrusted else { return (.overrideCandidate, .protectedFromCandidate) }
    return overrides ? (.overridesUser, .overriddenByRepository) : (.none, .none)
  }

  /// 実行時に読み込んだリポジトリ層が信頼済みとして合成対象になるか（パス解決失敗の層は内容を持たない）。
  static func isRepositoryTrusted(_ layers: LoadedLayers) -> Bool {
    layers.repositoryTarget != nil && layers.policy.isRepositoryTrusted
  }

  static func pluginsByName(_ plugins: [HarnessExtensionPlugin]) -> [String: HarnessExtensionPlugin]
  {
    Dictionary(plugins.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
  }

  private static func fullView(_ layers: LoadedLayers) -> HarnessExtensionCatalogView {
    let isTrusted = isRepositoryTrusted(layers)
    let mcp = resolveMCP(layers)
    let collided = mcp.collidedNames
    let repositoryLayer = layers.repository ?? layers.untrustedRepository
    let repositoryStandalone = repositoryLayer?.standalone
    let layerDiagnostics = [layers.user, layers.repository, layers.untrustedRepository]
      .compactMap { $0.map { $0.diagnostics + $0.plugins.diagnostics } }
    let disabledDiagnostics = [layers.userDisabledPlugins, layers.repositoryDisabledPlugins]
      .compactMap { $0?.diagnostics }
    return HarnessExtensionCatalogView(
      repositoryTarget: layers.repositoryTarget,
      policy: layers.policy,
      plugins: pluginEntries(layers, isTrusted: isTrusted, collided: collided),
      userStandalone: standaloneView(
        layers.user.standalone, counterpart: repositoryStandalone, isTrusted: isTrusted,
        collided: collided),
      repositoryStandalone: repositoryStandalone.map {
        standaloneView(
          $0, counterpart: layers.user.standalone, isTrusted: isTrusted, collided: collided)
      },
      layerDiagnostics: (layerDiagnostics + disabledDiagnostics).flatMap { $0 },
      mcpCollisions: mcp.collisions,
      userRuntimeIncomplete: layers.user.incomplete,
      repositoryRuntimeIncomplete: layers.repository?.incomplete ?? false,
      userInspectionIncomplete: layers.userDisabledPlugins?.incomplete ?? false,
      repositoryInspectionIncomplete: (layers.untrustedRepository?.incomplete ?? false)
        || (layers.repositoryDisabledPlugins?.incomplete ?? false),
      userPluginsListIncomplete: [layers.user.plugins, layers.userDisabledPlugins]
        .contains { $0?.isListIncomplete == true },
      repositoryPluginsListIncomplete: [
        layers.repository?.plugins, layers.repositoryDisabledPlugins,
        layers.untrustedRepository?.plugins,
      ].contains { $0?.isListIncomplete == true })
  }

  private static func pluginEntries(
    _ layers: LoadedLayers, isTrusted: Bool, collided: Set<String>
  ) -> [HarnessExtensionPluginEntry] {
    let disabled = layers.policy.disabledPlugins
    let userPlugins = layers.user.plugins.plugins + (layers.userDisabledPlugins?.plugins ?? [])
    let repositoryPlugins =
      [
        layers.repository?.plugins, layers.repositoryDisabledPlugins,
        layers.untrustedRepository?.plugins,
      ]
      .compactMap { $0?.plugins }.flatMap { $0 }
    let userByName = pluginsByName(userPlugins)
    let repositoryByName = pluginsByName(repositoryPlugins)
    let entries = (repositoryPlugins + userPlugins).map { plugin in
      let isEnabled = !disabled.contains(plugin.name)
      let isValid = plugin.validity == .valid
      let statuses = overrideStatuses(
        repositoryExists: repositoryByName[plugin.name] != nil,
        userExists: userByName[plugin.name] != nil, isTrusted: isTrusted, overrides: true)
      let isActive: Bool
      let status: HarnessExtensionOverrideStatus
      switch plugin.source {
      case .repository:
        (isActive, status) = (isTrusted && isEnabled && isValid, statuses.repository)
      case .user:
        let isReplaced = isTrusted && repositoryByName[plugin.name] != nil
        (isActive, status) = (isEnabled && isValid && !isReplaced, statuses.user)
      }
      return HarnessExtensionPluginEntry(
        plugin: plugin, isEnabled: isEnabled, isActive: isActive, overrideStatus: status,
        mcpServers: pluginMCPEntries(
          plugin, isActive: isActive, overrideStatus: status, collided: collided))
    }
    return entries.sorted { lhs, rhs in
      guard lhs.plugin.name.utf8.elementsEqual(rhs.plugin.name.utf8) else {
        return lhs.plugin.name.utf8.lexicographicallyPrecedes(rhs.plugin.name.utf8)
      }
      return lhs.plugin.source == .repository && rhs.plugin.source == .user
    }
  }

  /// 単発の 2 層関係。リポジトリ層の定義は有効な場合だけ同名のユーザー層定義を上書きする。
  private static func standaloneView(
    _ package: HarnessExtensionPackage, counterpart: HarnessExtensionPackage?, isTrusted: Bool,
    collided: Set<String>
  ) -> HarnessExtensionStandaloneView {
    let isRepository = package.source == .repository
    let skills = package.skills.map { skill in
      let other = counterpart?.skills.first { $0.name == skill.name }
      let (status, isActive) = standaloneRelation(
        validity: skill.validity, otherValidity: other?.validity, isRepository: isRepository,
        isTrusted: isTrusted)
      return HarnessExtensionSkillEntry(skill: skill, isActive: isActive, overrideStatus: status)
    }
    let roles = package.roles.map { role in
      let other = counterpart?.roles.first { $0.name == role.name }
      let (status, isActive) = standaloneRelation(
        validity: role.validity, otherValidity: other?.validity, isRepository: isRepository,
        isTrusted: isTrusted)
      return HarnessExtensionRoleEntry(role: role, isActive: isActive, overrideStatus: status)
    }
    return HarnessExtensionStandaloneView(
      source: package.source, resolvedRootPath: package.resolvedRootPath, skills: skills,
      roles: roles,
      mcpServers: standaloneMCPEntries(
        package, counterpart: counterpart, isTrusted: isTrusted, collided: collided),
      hooks: standaloneHookEntries(package, isTrusted: isTrusted),
      skillsIncomplete: package.skillsIncomplete, rolesIncomplete: package.rolesIncomplete,
      mcpIncomplete: package.mcpIncomplete, hooksIncomplete: package.hooksIncomplete,
      diagnostics: package.diagnostics)
  }

  static func standaloneRelation(
    validity: HarnessExtensionValidity, otherValidity: HarnessExtensionValidity?,
    isRepository: Bool, isTrusted: Bool
  ) -> (status: HarnessExtensionOverrideStatus, isActive: Bool) {
    let repositoryValidity = isRepository ? validity : otherValidity
    let statuses = overrideStatuses(
      repositoryExists: isRepository || otherValidity != nil,
      userExists: !isRepository || otherValidity != nil, isTrusted: isTrusted,
      overrides: repositoryValidity == .valid)
    guard validity == .valid else {
      return (isRepository ? statuses.repository : statuses.user, false)
    }
    if isRepository {
      return (statuses.repository, isTrusted)
    }
    let isReplaced = isTrusted && otherValidity == .valid
    return (statuses.user, !isReplaced)
  }
}
