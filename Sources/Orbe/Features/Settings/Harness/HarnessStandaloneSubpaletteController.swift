import SwiftUI

@MainActor
final class HarnessStandaloneSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessStandalone

  enum Page: Equatable {
    case overview
    case repositoryTrust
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

  func render(into palette: PaletteModel) -> Int? {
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
    }
  }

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
        view: catalog.full, config: config, errorMessage: errorMessage, l10n: l10n))
    rows = built.kinds
    palette.rows = built.items
    palette.customBodyFocusesCard = built.items.isEmpty
    let model = HarnessStandaloneModel(
      view: catalog.full, config: config, target: context.repositoryTarget, l10n: l10n)
    let copy = context.copyToClipboard
    palette.customBody = AnyView(
      HarnessStandaloneDetailView(
        model: model, followsRows: !built.items.isEmpty, onCopyRaw: { copy($0) }))
    palette.hint = l10n.string(
      built.items.contains(where: \.enabled)
        ? .settingsHarnessStandaloneHint : .settingsHarnessStandaloneHintBack)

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

  func show(_ next: Page, selecting selection: PendingSelection = .firstEnabled) {
    page = next
    errorMessage = nil
    pendingSelection = selection
    scrollsToTop = true
    host.requestRebuild(refocus: true)
  }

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

  private func handleExternalChange(_ kind: HarnessConfigChangeKind) {
    switch kind {
    case .databaseFault, .trust, .pluginEnablement, .pluginRegistration:
      reload()
      host.requestRebuild(refocus: false)
    case .fallbackPriorities, .fallbackPriorityNotes, .reservedPools, .manualSelection,
      .defaultEfforts:
      break
    }
  }

  func willLeave() {
    guard let listener else { return }
    summary.removeListener(listener)
    self.listener = nil
  }
}
