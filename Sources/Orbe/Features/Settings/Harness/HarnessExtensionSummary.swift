import Foundation

struct HarnessExtensionScanRequest: Sendable {
  let userRoot: URL
  let repositoryTarget: HarnessRepositoryTarget?
  let workspaceId: UUID
  let config: HarnessConfigSnapshot

  func load() -> HarnessExtensionCatalog {
    let config = config
    let workspaceId = workspaceId
    if let repositoryTarget {
      return HarnessExtensionCatalogLoader.loadForInspection(
        userRoot: userRoot, repositoryTarget: repositoryTarget,
        policy: config.extensionCatalogPolicy(target: repositoryTarget, workspaceId: workspaceId))
    }
    return HarnessExtensionCatalogLoader.loadForInspection(
      userRoot: userRoot, repositoryPath: nil,
      policyForTarget: { config.extensionCatalogPolicy(target: $0, workspaceId: workspaceId) })
  }
}

struct HarnessExtensionSummary: Equatable {
  let isConfigAvailable: Bool
  let hasRepositoryTarget: Bool
  let isRepositoryTrusted: Bool
  let repositoryPluginCount: Int
  let repositoryStandaloneCount: Int
  let repositoryNeedsReview: Bool
  let standaloneCount: Int
  let hasStandaloneAttention: Bool
  let pluginCount: Int
  let hasPluginAttention: Bool

  init(catalog: HarnessExtensionCatalog) {
    let view = catalog.full
    if case .unavailable = view.policy {
      isConfigAvailable = false
    } else {
      isConfigAvailable = true
    }
    hasRepositoryTarget = view.repositoryTarget != nil
    isRepositoryTrusted = hasRepositoryTarget && view.policy.isRepositoryTrusted
    let repositoryPlugins = view.plugins.filter { $0.plugin.source == .repository }
    repositoryPluginCount = repositoryPlugins.count
    repositoryStandaloneCount = view.repositoryStandalone.map(Self.elementCount) ?? 0
    standaloneCount = HarnessStandaloneCounts(view: view).total
    hasStandaloneAttention =
      view.layerDiagnostics.contains { $0.section == .root }
      || Self.standaloneNeedsReview(view.userStandalone)
      || view.repositoryStandalone.map {
        (!view.policy.isRepositoryTrusted && Self.elementCount($0) > 0)
          || Self.standaloneNeedsReview($0)
      } == true
      || view.mcpCollisions.contains { $0.sources.contains { $0.plugin == nil } }
    repositoryNeedsReview =
      view.layerDiagnostics.contains { $0.source == .repository }
      || view.repositoryRuntimeIncomplete || view.repositoryInspectionIncomplete
      || repositoryPlugins.contains {
        Self.needsReview($0.plugin.validity, $0.plugin.diagnostics)
          || $0.plugin.package.map(Self.packageNeedsReview) == true
      }
      || view.repositoryStandalone.map(Self.standaloneNeedsReview) == true
    let groups = HarnessPluginGroup.groups(from: view)
    pluginCount = groups.count
    hasPluginAttention =
      view.layerDiagnostics.contains { $0.section == .root || $0.section == .plugins }
      || groups.contains { $0.severity(in: view) != .ok }
      || view.mcpCollisions.contains { $0.sources.contains { $0.plugin != nil } }
  }

  var repositoryElementCount: Int { repositoryPluginCount + repositoryStandaloneCount }

  func repositoryTrustDetail(l10n: LocalizationStore) -> String {
    guard isConfigAvailable else { return l10n.string(.settingsHarnessExtDbUnavailable) }
    guard hasRepositoryTarget else { return l10n.string(.settingsHarnessExtTargetUnresolved) }
    if isRepositoryTrusted {
      let trusted = l10n.string(.settingsHarnessExtTrusted)
      return repositoryNeedsReview
        ? Self.joined([trusted, l10n.string(.settingsHarnessExtNeedsReview)]) : trusted
    }
    var parts = [l10n.string(.settingsHarnessExtUntrusted)]
    if repositoryPluginCount > 0 {
      parts.append(l10n.format(.settingsHarnessExtCountPlugins, repositoryPluginCount))
    }
    if repositoryStandaloneCount > 0 {
      parts.append(l10n.format(.settingsHarnessExtCountStandalone, repositoryStandaloneCount))
    }
    if repositoryElementCount == 0, repositoryNeedsReview {
      parts.append(l10n.string(.settingsHarnessExtNeedsReview))
    }
    return Self.joined(parts)
  }

  func pluginsDetail(l10n: LocalizationStore) -> String? {
    guard isConfigAvailable else { return l10n.string(.settingsHarnessExtDbUnavailable) }
    let review = l10n.string(.settingsHarnessExtNeedsReview)
    guard pluginCount > 0 else { return hasPluginAttention ? review : nil }
    let count = l10n.plural(
      pluginCount, one: .settingsHarnessPluginsCountOne, other: .settingsHarnessPluginsCountOther)
    return hasPluginAttention ? Self.joined([count, review]) : count
  }

  func standaloneDetail(l10n: LocalizationStore) -> String? {
    guard isConfigAvailable else { return l10n.string(.settingsHarnessExtDbUnavailable) }
    let review = l10n.string(.settingsHarnessExtNeedsReview)
    guard standaloneCount > 0 else { return hasStandaloneAttention ? review : nil }
    let count = l10n.plural(
      standaloneCount, one: .settingsHarnessStandaloneCountOne,
      other: .settingsHarnessStandaloneCountOther)
    return hasStandaloneAttention ? Self.joined([count, review]) : count
  }

  static func joined(_ parts: [String]) -> String {
    parts.joined(separator: " · ")
  }

  private static func elementCount(_ view: HarnessExtensionStandaloneView) -> Int {
    view.skillGroups.count + view.agentGroups.count + view.mcpServers.count + view.hooks.count
  }

  private static func packageNeedsReview(_ package: HarnessExtensionPackage) -> Bool {
    package.incomplete || package.diagnostics.contains { $0.diagnostic.needsReview }
      || package.skills.contains { needsReview($0.validity, $0.diagnostics) }
      || package.agents.contains { needsReview($0.validity, $0.diagnostics) }
      || package.mcpServers.contains { needsReview($0.validity, $0.diagnostics) }
      || package.hooks.contains { needsReview($0.validity, $0.diagnostics) }
  }

  private static func standaloneNeedsReview(_ view: HarnessExtensionStandaloneView) -> Bool {
    HarnessStandaloneModel.isIncomplete(view)
      || view.diagnostics.contains { $0.diagnostic.needsReview }
      || view.skills.contains { needsReview($0.skill.validity, $0.skill.diagnostics) }
      || view.agents.contains { needsReview($0.agent.validity, $0.agent.diagnostics) }
      || view.mcpServers.contains { needsReview($0.server.validity, $0.server.diagnostics) }
      || view.hooks.contains { needsReview($0.handler.validity, $0.handler.diagnostics) }
  }

  private static func needsReview(
    _ validity: HarnessExtensionValidity, _ diagnostics: [HarnessExtensionDiagnostic]
  ) -> Bool {
    validity == .invalid || diagnostics.contains(where: \.needsReview)
  }
}
