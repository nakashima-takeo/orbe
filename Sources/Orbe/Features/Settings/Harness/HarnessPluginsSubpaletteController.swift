import SwiftUI

/// 「プラグイン」サブパレット。一覧 → 詳細（有効設定・役割・同梱要素）→ 役割の優先順編集の 3 段と、
/// 一覧・詳細から入るリポジトリの信頼確認面を持つ。
@MainActor
final class HarnessPluginsSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessPlugins

  enum TrustReturn: Equatable {
    case list
    case detail(String)
  }

  enum Page: Equatable {
    case list
    case detail(String)
    case repositoryTrust(TrustReturn)
    case rolePriority(plugin: String, role: String)
  }

  enum PendingSelection: Equatable {
    case firstEnabled
    case list(HarnessPluginRows.ListRowKind)
    case detail(HarnessPluginRows.DetailRowKind)
  }

  let context: HarnessSettingsContext
  let host: SettingsSubpaletteHost
  let summary: HarnessExtensionSummarySession
  var page: Page = .list
  private(set) var config: HarnessConfigSnapshot
  private(set) var catalog: HarnessExtensionCatalog
  private(set) var groups: [HarnessPluginGroup] = []
  var errorMessage: String?
  /// ページ切替で絞り込み欄の文字列を持ち越さない（一覧とピッカーのクエリを隔離する）。
  var pendingClearQuery = false
  var pendingSelection: PendingSelection? = .firstEnabled
  var listRows: [HarnessPluginRows.ListRowKind] = []
  var detailRows: [HarnessPluginRows.DetailRowKind] = []
  private(set) var rolePriority: HarnessRolePriorityPage?
  private var lastRenderedDetail: String?
  private var lastDetailBannerSignature: [String] = []
  private var listener: UUID?

  init(
    context: HarnessSettingsContext, host: SettingsSubpaletteHost,
    summary: HarnessExtensionSummarySession
  ) {
    self.context = context
    self.host = host
    self.summary = summary
    (config, catalog) = summary.loadNow()
    groups = HarnessPluginGroup.groups(from: catalog.full)
    listener = summary.addListener { [weak self] kind in self?.handleExternalChange(kind) }
  }

  var trustActions: HarnessRepositoryTrustActions {
    HarnessRepositoryTrustActions(context: context, summary: summary, l10n: host.localization)
  }

  func group(named name: String) -> HarnessPluginGroup? {
    groups.first { $0.name == name }
  }

  // MARK: - 描画

  /// 表示中の対象が消えた・編集できなくなったときはここで上位の画面へ戻し、新しい画面へ焦点を置き直す
  /// （不可視の入力欄やカードに焦点を残さない）。書込・外部変更はこの描画に強制復帰を委ねる。
  func render(into palette: PaletteModel) -> Int? {
    let didFallBack = enforceInvariants()
    let selection = renderPage(into: palette)
    if didFallBack { host.focus() }
    return selection
  }

  private func renderPage(into palette: PaletteModel) -> Int? {
    if case .rolePriority = page, let rolePriority {
      pendingClearQuery = false
      return rolePriority.render(into: palette)
    }
    if page != .list || pendingClearQuery {
      pendingClearQuery = false
      palette.query = ""
    }
    palette.clearScrollEdgeRequest()
    switch page {
    case .list:
      return renderList(into: palette)
    case .detail(let name):
      return renderDetail(name: name, into: palette)
    case .repositoryTrust:
      renderRepositoryTrust(into: palette)
      return nil
    case .rolePriority:
      return nil
    }
  }

  private func renderList(into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    lastRenderedDetail = nil
    palette.fieldVisible = true
    palette.fieldIsFilter = true
    palette.placeholder = l10n.string(.settingsHarnessPluginsPlaceholder)
    palette.breadcrumb = l10n.string(.settingsHarnessPluginsBreadcrumb)
    palette.headerPills = [context.targetHeaderPill(l10n: l10n)]
    palette.segments = []
    palette.caption = ""
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.hint = l10n.string(.settingsHarnessPluginsListHint)
    let built = HarnessPluginRows.buildList(
      HarnessPluginRows.ListInput(
        groups: groups, query: palette.query, view: catalog.full, config: config,
        workspaceId: context.workspaceId, errorMessage: errorMessage, l10n: l10n))
    listRows = built.kinds
    palette.rows = built.items
    return takeSelection(kinds: built.kinds, items: built.items) { pending in
      if case .list(let kind) = pending { return kind }
      return nil
    }
  }

  /// 上段が空のときは下段だけの面になり、カードがキーを受ける（`←` / `Esc` で戻れるようにする）。
  private func renderDetail(name: String, into palette: PaletteModel) -> Int? {
    guard let group = group(named: name) else { return nil }
    let l10n = host.localization
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.breadcrumb = l10n.format(
      .settingsHarnessPluginDetailBreadcrumb, HarnessPluginRows.safeName(name))
    palette.headerPills = [context.targetHeaderPill(l10n: l10n)]
    palette.segments = []
    palette.caption = ""
    let built = HarnessPluginRows.buildDetail(
      HarnessPluginRows.DetailInput(
        group: group, config: config, workspaceId: context.workspaceId,
        workspaceName: context.workspaceName, hasTarget: context.repositoryTarget != nil,
        errorMessage: errorMessage, l10n: l10n))
    detailRows = built.kinds
    palette.rows = built.items
    palette.customBodyFocusesCard = built.items.isEmpty
    palette.hint = l10n.string(
      built.items.contains(where: \.enabled)
        ? .settingsHarnessPluginDetailHint : .settingsHarnessPluginDetailHintBack)
    let info = HarnessPluginDetailInfoModel(group: group, view: catalog.full, l10n: l10n)
    let copy = context.copyToClipboard
    palette.customBody = AnyView(
      HarnessPluginDetailInfoView(model: info, onCopyRaw: { copy($0) }))

    // 別のプラグインへの入場時と、バナーの出現・変化時だけ先頭へ戻す（同じ詳細での切替は位置を保つ）。
    let signature = zip(built.kinds, built.items).compactMap { kind, item in
      kind == .errorBanner || kind == .untrustedGuide ? item.label : nil
    }
    if lastRenderedDetail != name
      || (!signature.isEmpty && signature != lastDetailBannerSignature)
    {
      palette.requestScrollEdge(.top)
    }
    lastRenderedDetail = name
    lastDetailBannerSignature = signature
    return takeSelection(kinds: built.kinds, items: built.items) { pending in
      if case .detail(let kind) = pending { return kind }
      return nil
    }
  }

  private func renderRepositoryTrust(into palette: PaletteModel) {
    lastRenderedDetail = nil
    trustActions.render(
      model: HarnessRepositoryTrustModel(
        context: context, config: config, catalog: catalog, errorMessage: errorMessage),
      breadcrumb: host.localization.string(.settingsHarnessRepoTrustBreadcrumb),
      into: palette,
      onTrust: { [weak self] in self?.trustRepository() },
      onRevoke: { [weak self] in self?.revokeRepository() })
  }

  /// 保留中の選択先があればその行、無ければ先頭の選択可能行（初回・絞り込み変更時）を返す。
  private func takeSelection<Kind: Equatable>(
    kinds: [Kind], items: [PaletteModel.RowItem], match: (PendingSelection) -> Kind?
  ) -> Int? {
    guard let pending = pendingSelection else { return nil }
    pendingSelection = nil
    if let kind = match(pending), let index = kinds.firstIndex(of: kind), items[index].enabled {
      return index
    }
    return items.firstIndex(where: \.enabled)
  }

  // MARK: - 遷移

  func show(
    _ next: Page, selecting selection: PendingSelection = .firstEnabled,
    rolePriority nextRolePriority: HarnessRolePriorityPage? = nil
  ) {
    stopRolePriority()
    rolePriority = nextRolePriority
    page = next
    errorMessage = nil
    pendingClearQuery = true
    pendingSelection = selection
    host.requestRebuild(refocus: true)
  }

  func openRolePriority(plugin: String, role: String) {
    guard context.configStore.isAvailable else { return }
    show(
      .rolePriority(plugin: plugin, role: role),
      rolePriority: HarnessRolePriorityPage(
        role: role, context: context, host: host,
        onDatabaseBroken: { [weak self] message in self?.onDatabaseBroken(message) }))
  }

  func returnFromTrust(_ target: TrustReturn) {
    switch target {
    case .list: show(.list, selecting: .list(.untrustedGuide))
    case .detail(let name): show(.detail(name), selecting: .detail(.untrustedGuide))
    }
  }

  // MARK: - 書込

  func reload() {
    (config, catalog) = summary.loadNow()
    groups = HarnessPluginGroup.groups(from: catalog.full)
  }

  /// 成功・失敗とも読み直して再描画する。失敗時は理由を先頭のバナーへ出す。
  func write(selecting selection: PendingSelection?, _ body: () throws -> Void) {
    do {
      try summary.performMutation(body)
      errorMessage = nil
    } catch {
      errorMessage = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
    }
    reload()
    pendingSelection = selection
    host.requestRebuild(refocus: false)
  }

  func trustRepository() {
    guard case .repositoryTrust = page,
      HarnessRepositoryTrustModel.state(target: context.repositoryTarget, config: config)
        == .untrusted,
      context.configStore.isAvailable
    else { return }
    errorMessage = trustActions.trust()
    reload()
    host.requestRebuild(refocus: true)
  }

  func revokeRepository() {
    guard case .repositoryTrust = page,
      case .trusted = HarnessRepositoryTrustModel.state(
        target: context.repositoryTarget, config: config),
      context.configStore.isAvailable
    else { return }
    errorMessage = trustActions.revoke()
    reload()
    host.requestRebuild(refocus: true)
  }

  // MARK: - 外部変更と安全な復帰

  private func handleExternalChange(_ kind: HarnessConfigChangeKind) {
    switch kind {
    case .databaseFault, .trust, .pluginEnablement:
      reload()
      host.requestRebuild(refocus: false)
    case .fallbackPriorities:
      config = context.configStore.snapshot()
      guard case .detail = page else { return }
      host.requestRebuild(refocus: false)
    case .reservedPools, .manualSelection:
      break
    }
  }

  /// 優先順の書込で DB の破損が分かったときは、理由を保持したまま詳細へ戻す。
  private func onDatabaseBroken(_ message: String) {
    reload()
    errorMessage = message
    host.requestRebuild(refocus: true)
  }

  /// 表示中の対象が消えた・編集できなくなったときは、上位の画面へ戻す。戻したら `true`。
  private func enforceInvariants() -> Bool {
    switch page {
    case .list, .repositoryTrust:
      return false
    case .detail(let name):
      guard group(named: name) == nil else { return false }
      fallBack(to: .list)
    case .rolePriority(let plugin, let role):
      guard let group = group(named: plugin) else {
        fallBack(to: .list)
        return true
      }
      let isEditable =
        context.configStore.isAvailable
        && group.editableRoles.contains { $0.name.rawValue == role }
      guard !isEditable else { return false }
      fallBack(to: .detail(plugin), selecting: .detail(.role(role)))
    }
    return true
  }

  private func fallBack(to next: Page, selecting selection: PendingSelection = .firstEnabled) {
    stopRolePriority()
    page = next
    pendingClearQuery = true
    pendingSelection = selection
  }

  private func stopRolePriority() {
    rolePriority?.stop()
    rolePriority = nil
  }

  func willLeave() {
    stopRolePriority()
    guard let listener else { return }
    summary.removeListener(listener)
    self.listener = nil
  }
}
