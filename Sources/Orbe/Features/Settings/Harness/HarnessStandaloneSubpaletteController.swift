import SwiftUI

/// 「ローカル単発」サブパレット。ユーザー層と `.orbe/` 直下の単発を 1 面（上段に未信頼の誘導と役割の優先順、
/// 下段に配置・定義・診断）で示し、役割の優先順編集とリポジトリの信頼確認面へ 1 段だけ潜る。
@MainActor
final class HarnessStandaloneSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessStandalone

  enum Page: Equatable {
    case overview
    case repositoryTrust
    case rolePriority(String)
  }

  enum PendingSelection: Equatable {
    case firstEnabled
    case row(HarnessStandaloneRows.RowKind)
  }

  let context: HarnessSettingsContext
  let host: SettingsSubpaletteHost
  let summary: HarnessExtensionSummarySession
  private(set) var page: Page = .overview
  private(set) var config: HarnessConfigSnapshot
  private(set) var catalog: HarnessExtensionCatalog
  private(set) var errorMessage: String?
  private(set) var rows: [HarnessStandaloneRows.RowKind] = []
  private(set) var rolePriority: HarnessRolePriorityPage?
  private var pendingSelection: PendingSelection? = .firstEnabled
  private var scrollsToTop = true
  private var lastBannerSignature: [String] = []
  private var listener: UUID?

  init(
    context: HarnessSettingsContext, host: SettingsSubpaletteHost,
    summary: HarnessExtensionSummarySession
  ) {
    self.context = context
    self.host = host
    self.summary = summary
    (config, catalog) = summary.loadNow()
    listener = summary.addListener { [weak self] kind in self?.handleExternalChange(kind) }
  }

  var trustActions: HarnessRepositoryTrustActions {
    HarnessRepositoryTrustActions(context: context, summary: summary, l10n: host.localization)
  }

  // MARK: - 描画

  /// 外部変更で上位の画面へ戻した描画では、新しい画面へ焦点を置き直す（不可視の入力欄に焦点を残さない）。
  func render(into palette: PaletteModel) -> Int? {
    let didFallBack = enforceInvariants()
    let selection = renderPage(into: palette)
    if didFallBack { host.focus() }
    return selection
  }

  private func renderPage(into palette: PaletteModel) -> Int? {
    if case .rolePriority = page, let rolePriority {
      return rolePriority.render(into: palette)
    }
    palette.query = ""
    palette.clearScrollEdgeRequest()
    switch page {
    case .overview:
      return renderOverview(into: palette)
    case .repositoryTrust:
      trustActions.render(
        model: HarnessRepositoryTrustModel(
          context: context, config: config, catalog: catalog, errorMessage: errorMessage),
        breadcrumb: host.localization.string(.settingsHarnessRepoTrustBreadcrumb),
        into: palette,
        onTrust: { [weak self] in self?.trustRepository() },
        onRevoke: { [weak self] in self?.revokeRepository() })
      return nil
    case .rolePriority:
      return nil
    }
  }

  /// 上段が空のときは下段だけの面になり、カードがキーを受ける（`←` / `Esc` で戻れるようにする）。
  private func renderOverview(into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.breadcrumb = l10n.string(.settingsHarnessStandaloneBreadcrumb)
    palette.headerPills = [context.targetHeaderPill(l10n: l10n)]
    palette.segments = []
    palette.caption = ""
    let built = HarnessStandaloneRows.build(
      HarnessStandaloneRows.Input(
        view: catalog.full, config: config, workspaceId: context.workspaceId,
        errorMessage: errorMessage, l10n: l10n))
    rows = built.kinds
    palette.rows = built.items
    palette.customBodyFocusesCard = built.items.isEmpty
    let model = HarnessStandaloneModel(
      view: catalog.full, config: config, target: context.repositoryTarget, l10n: l10n)
    let copy = context.copyToClipboard
    palette.customBody = AnyView(HarnessStandaloneDetailView(model: model, onCopyRaw: { copy($0) }))
    palette.hint = l10n.string(
      built.items.contains(where: \.enabled)
        ? .settingsHarnessStandaloneHint : .settingsHarnessStandaloneHintBack)

    // 入場時と、バナーの出現・変化時だけ先頭へ戻す（同じ面での再描画は位置を保つ）。
    let signature = zip(built.kinds, built.items).compactMap { kind, item in
      kind == .errorBanner || kind == .untrustedGuide ? item.label : nil
    }
    if scrollsToTop || (!signature.isEmpty && signature != lastBannerSignature) {
      palette.requestScrollEdge(.top)
    }
    scrollsToTop = false
    lastBannerSignature = signature
    return takeSelection(kinds: built.kinds, items: built.items)
  }

  /// 保留中の選択先があればその行、無ければ先頭の選択可能行を返す。
  private func takeSelection(
    kinds: [HarnessStandaloneRows.RowKind], items: [PaletteModel.RowItem]
  ) -> Int? {
    guard let pending = pendingSelection else { return nil }
    pendingSelection = nil
    if case .row(let kind) = pending, let index = kinds.firstIndex(of: kind), items[index].enabled {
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
    pendingSelection = selection
    scrollsToTop = true
    host.requestRebuild(refocus: true)
  }

  func openRolePriority(_ role: String) {
    guard context.configStore.isAvailable else { return }
    show(
      .rolePriority(role),
      rolePriority: HarnessRolePriorityPage(
        role: role, context: context, host: host,
        onDatabaseBroken: { [weak self] message in self?.onDatabaseBroken(message) }))
  }

  // MARK: - 書込

  private func reload() {
    (config, catalog) = summary.loadNow()
  }

  func trustRepository() {
    guard page == .repositoryTrust,
      HarnessRepositoryTrustModel.state(target: context.repositoryTarget, config: config)
        == .untrusted,
      context.configStore.isAvailable
    else { return }
    errorMessage = trustActions.trust()
    reload()
    host.requestRebuild(refocus: true)
  }

  func revokeRepository() {
    guard page == .repositoryTrust,
      case .trusted = HarnessRepositoryTrustModel.state(
        target: context.repositoryTarget, config: config),
      context.configStore.isAvailable
    else { return }
    errorMessage = trustActions.revoke()
    reload()
    host.requestRebuild(refocus: true)
  }

  // MARK: - 外部変更と安全な復帰

  /// プラグインの有効化は単発の MCP サーバーとの衝突を変えるため、信頼・破損と同じく読み直す。
  private func handleExternalChange(_ kind: HarnessConfigChangeKind) {
    switch kind {
    case .databaseFault, .trust, .pluginEnablement:
      reload()
      let didFallBack = enforceInvariants()
      host.requestRebuild(refocus: didFallBack)
    case .fallbackPriorities:
      config = context.configStore.snapshot()
      guard page == .overview else { return }
      host.requestRebuild(refocus: false)
    case .reservedPools, .manualSelection:
      break
    }
  }

  /// 優先順の書込で DB の破損が分かったときは、理由を保持したまま一覧へ戻す。
  private func onDatabaseBroken(_ message: String) {
    reload()
    enforceInvariants()
    errorMessage = message
    host.requestRebuild(refocus: true)
  }

  /// 編集中の役割が実行対象でなくなった・DB を使えなくなったときは一覧へ戻す。戻したら `true`。
  @discardableResult
  func enforceInvariants() -> Bool {
    guard case .rolePriority(let role) = page else { return false }
    let isEditable =
      context.configStore.isAvailable
      && HarnessStandaloneRows.editableRoles(in: catalog.full).contains {
        $0.role.name.rawValue == role
      }
    guard !isEditable else { return false }
    stopRolePriority()
    page = .overview
    pendingSelection = .row(.role(role))
    scrollsToTop = true
    return true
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
