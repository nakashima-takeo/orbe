import SwiftUI

struct HarnessRepositoryTrustModel: Equatable {
  enum State: Equatable {
    case unresolved
    case databaseUnavailable
    case trustedAsWorkspace
    case trusted(Date?)
    case untrusted
  }

  struct PluginCard: Equatable {
    let name: HarnessExtensionText
    let meta: [HarnessExtensionMetaField]
    let replacesUser: Bool
    let isInvalid: Bool
    let diagnostics: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
    let items: HarnessExtensionPackageItems?
    let notes: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
  }

  let state: State
  let targetName: String?
  let targetPath: String?
  let isGitScope: Bool
  let errorMessage: String?
  let plugins: HarnessExtensionPreviewSection<PluginCard>
  let standalone: HarnessExtensionPackageItems
  let layerDiagnostics: HarnessExtensionPreviewSection<HarnessExtensionDiagnosticItem>
  let isIncomplete: Bool
  let containsHiddenCharacters: Bool
  let hasTruncatedContent: Bool

  var canTrust: Bool { state == .untrusted }
  var canRevoke: Bool {
    if case .trusted = state { return true }
    return false
  }

  var isEmpty: Bool {
    plugins.isEmpty && standalone.isEmpty && standalone.diagnostics.isEmpty
      && layerDiagnostics.isEmpty && !isIncomplete
  }

  @MainActor
  init(
    context: HarnessSettingsContext, config: HarnessConfigSnapshot,
    catalog: HarnessExtensionCatalog, errorMessage: String?
  ) {
    let view = catalog.full
    let target = context.repositoryTarget
    self.errorMessage = errorMessage
    targetName = context.sanitizedTargetName
    targetPath = target.map { HarnessSettingsContext.abbreviateHomePath($0.worktreeRoot) }
    isGitScope = target?.scope.kind == .git
    state = Self.state(target: target, config: config)

    var builder = HarnessExtensionPreviewBuilder()
    let repositoryPlugins =
      target == nil ? [] : view.plugins.filter { $0.plugin.source == .repository }
    plugins = builder.section(repositoryPlugins) { builder, entry in
      Self.pluginCard(entry, builder: &builder)
    }
    standalone =
      view.repositoryStandalone.map {
        Self.standaloneItems($0, builder: &builder)
      } ?? HarnessExtensionPackageItems()
    layerDiagnostics = builder.layerDiagnostics(
      view.layerDiagnostics.filter { $0.source == .repository })
    isIncomplete =
      target != nil && (view.repositoryRuntimeIncomplete || view.repositoryInspectionIncomplete)
    containsHiddenCharacters = builder.containsHiddenCharacters
    hasTruncatedContent = builder.hasTruncatedContent
  }

  static func state(target: HarnessRepositoryTarget?, config: HarnessConfigSnapshot) -> State {
    guard let target else { return .unresolved }
    guard config.isAvailable else { return .databaseUnavailable }
    return switch config.trustBasis(of: target) {
    case .workspace: .trustedAsWorkspace
    case .recorded(let record): .trusted(record.trustedAt)
    case nil: .untrusted
    }
  }

  private static func pluginCard(
    _ entry: HarnessExtensionPluginEntry, builder: inout HarnessExtensionPreviewBuilder
  ) -> PluginCard {
    let plugin = entry.plugin
    let conflicted = Set(entry.mcpServers.filter(\.isConflicted).map(\.server.name))
    return PluginCard(
      name: builder.text(plugin.name, .identifier),
      meta: builder.manifest(plugin.manifest),
      replacesUser: entry.overrideStatus == .overridesUser
        || entry.overrideStatus == .overrideCandidate,
      isInvalid: plugin.validity == .invalid,
      diagnostics: builder.diagnostics(plugin.diagnostics.filter(\.needsReview)),
      items: plugin.package.map { builder.package($0, conflictedServers: conflicted) },
      notes: builder.diagnostics(plugin.diagnostics.filter { !$0.needsReview }))
  }

  private static func standaloneItems(
    _ view: HarnessExtensionStandaloneView, builder: inout HarnessExtensionPreviewBuilder
  ) -> HarnessExtensionPackageItems {
    let mcpServers = builder.section(view.mcpServers) {
      $0.mcpServer($1.server, isConflicted: $1.isConflicted)
    }
    let hooks = builder.section(view.hooks) { $0.hook($1.handler) }
    let agents = builder.groupedSection(view.agentGroups) { $0.agent($1.agent) }
    let skills = builder.groupedSection(view.skillGroups) { $0.skill($1.skill) }
    return HarnessExtensionPackageItems(
      skills: skills, agents: agents, mcpServers: mcpServers, hooks: hooks,
      diagnostics: builder.layerDiagnostics(view.diagnostics),
      incomplete: view.skillsIncomplete || view.agentsIncomplete || view.mcpIncomplete
        || view.hooksIncomplete)
  }
}

@MainActor
struct HarnessRepositoryTrustActions {
  let context: HarnessSettingsContext
  let summary: HarnessExtensionSummarySession
  let l10n: LocalizationStore

  func trust() -> String? {
    guard let scope = context.repositoryTarget?.scope else { return nil }
    return perform { try context.configStore.setRepositoryTrust(scope: scope) }
  }

  func revoke() -> String? {
    guard let scope = context.repositoryTarget?.scope else { return nil }
    return perform { _ = try context.configStore.revokeRepositoryTrust(scope: scope) }
  }

  private func perform(_ write: () throws -> Void) -> String? {
    do {
      try summary.performMutation(write)
      return nil
    } catch {
      return HarnessSettingsContext.sanitizedStoreError(error, l10n: l10n)
    }
  }

  func render(
    model: HarnessRepositoryTrustModel, breadcrumb: String, into palette: PaletteModel,
    onTrust: @escaping () -> Void, onRevoke: @escaping () -> Void
  ) {
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.breadcrumb = breadcrumb
    palette.headerPills = [context.targetHeaderPill(l10n: l10n)]
    palette.segments = []
    palette.caption = ""
    palette.rows = []
    palette.customBodyFocusesCard = true
    let copy = context.copyToClipboard
    palette.customBody = AnyView(
      HarnessRepositoryTrustView(
        model: model, onTrust: onTrust, onRevoke: onRevoke, onCopyRaw: { copy($0) }))
    let hintKey: L10nKey =
      model.canTrust
      ? .settingsHarnessRepoTrustHintTrust
      : model.canRevoke ? .settingsHarnessRepoTrustHintRevoke : .settingsHarnessRepoTrustHintBack
    palette.hint = l10n.string(hintKey)
  }
}
