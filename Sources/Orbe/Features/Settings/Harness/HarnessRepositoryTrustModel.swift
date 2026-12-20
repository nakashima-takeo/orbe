import SwiftUI

/// 「リポジトリの信頼」確認面の表示データ。`.orbe/` の静的プレビューは、表示しなかった部分も含めて
/// 不可視文字を全件走査した結果を持つ。
struct HarnessRepositoryTrustModel: Equatable {
  enum State: Equatable {
    case unresolved
    case databaseUnavailable
    case trusted(Date?)
    case untrusted
  }

  struct PluginCard: Equatable {
    let name: HarnessExtensionText
    let meta: [HarnessExtensionMetaField]
    let replacesUser: Bool
    let isInvalid: Bool
    let diagnostics: [HarnessExtensionDiagnosticItem]
    /// `nil` は定義エラーで配下を読み込んでいない。
    let items: HarnessExtensionPackageItems?
  }

  let state: State
  let targetName: String?
  let targetPath: String?
  let orbePath: String?
  let isGitScope: Bool
  let errorMessage: String?
  let plugins: HarnessExtensionPreviewSection<PluginCard>
  let standalone: HarnessExtensionPackageItems
  let layerDiagnostics: [HarnessExtensionDiagnosticItem]
  let isIncomplete: Bool
  let containsHiddenCharacters: Bool
  let hasTruncatedContent: Bool

  var canTrust: Bool { state == .untrusted }
  var canRevoke: Bool {
    if case .trusted = state { return true }
    return false
  }

  var isEmpty: Bool {
    plugins.isEmpty && standalone.isEmpty && layerDiagnostics.isEmpty && !isIncomplete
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
    orbePath = target.map {
      HarnessSettingsContext.abbreviateHomePath(
        HarnessExtensionPackageReader.joinedPath($0.worktreeRoot, ".orbe"))
    }
    isGitScope = target?.scope.kind == .git
    state = Self.state(target: target, config: config)

    var builder = HarnessExtensionPreviewBuilder()
    let conflicted = Set(
      view.plugins.flatMap(\.mcpServers).filter(\.isConflicted).map(\.server.name)
        + (view.repositoryStandalone?.mcpServers.filter(\.isConflicted).map(\.server.name) ?? []))
    let repositoryPlugins =
      target == nil ? [] : view.plugins.filter { $0.plugin.source == .repository }
    plugins = builder.section(repositoryPlugins) { builder, entry in
      Self.pluginCard(entry, conflicted: conflicted, builder: &builder)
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
    guard config.isRepositoryTrusted(scope: target.scope) else { return .untrusted }
    return .trusted(config.extensions.trustedRepositories[target.scope]?.trustedAt)
  }

  private static func pluginCard(
    _ entry: HarnessExtensionPluginEntry, conflicted: Set<String>,
    builder: inout HarnessExtensionPreviewBuilder
  ) -> PluginCard {
    let plugin = entry.plugin
    return PluginCard(
      name: builder.text(plugin.name, .identifier),
      meta: builder.manifest(plugin.manifest),
      replacesUser: entry.overrideStatus == .overridesUser,
      isInvalid: plugin.validity == .invalid,
      diagnostics: builder.diagnostics(plugin.diagnostics),
      items: plugin.package.map { builder.package($0, conflictedServers: conflicted) })
  }

  private static func standaloneItems(
    _ view: HarnessExtensionStandaloneView, builder: inout HarnessExtensionPreviewBuilder
  ) -> HarnessExtensionPackageItems {
    HarnessExtensionPackageItems(
      skills: builder.section(view.skills) { $0.skill($1.skill) },
      roles: builder.section(view.roles) { $0.role($1.role) },
      mcpServers: builder.section(view.mcpServers) {
        $0.mcpServer($1.server, isConflicted: $1.isConflicted)
      },
      hooks: builder.section(view.hooks) { $0.hook($1.handler) },
      diagnostics: builder.layerDiagnostics(view.diagnostics),
      incomplete: view.skillsIncomplete || view.rolesIncomplete || view.mcpIncomplete
        || view.hooksIncomplete)
  }
}

/// 信頼の付与と取消。書込はサブパレット自身の変更として要約セッション経由で行う。
@MainActor
struct HarnessRepositoryTrustActions {
  let context: HarnessSettingsContext
  let summary: HarnessExtensionSummarySession
  let l10n: LocalizationStore

  /// 成功で `nil`、失敗で表示用の理由を返す。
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

  /// 確認面を `palette` へ投影する（`customBody` 単体・カードがキーを受ける）。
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
