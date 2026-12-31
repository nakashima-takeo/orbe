import SwiftUI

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
    case registration
    case selection
    case repositoryTrust(TrustReturn)
  }

  enum PendingSelection: Equatable {
    case firstEnabled
    case list(HarnessPluginRows.ListRowKind)
    case detail(HarnessPluginRows.DetailRowKind)
    case registration(HarnessPluginRows.RegistrationRowKind)
    case selection(HarnessPluginRows.SelectionRowKind)
    case firstSelectableItem
  }

  let context: HarnessSettingsContext
  let host: SettingsSubpaletteHost
  let summary: HarnessExtensionSummarySession
  var page: Page = .list
  private(set) var config: HarnessConfigSnapshot
  private(set) var catalog: HarnessExtensionCatalog
  private(set) var groups: [HarnessPluginGroup] = []
  var errorMessage: String?
  var pendingClearQuery = false
  var pendingSelection: PendingSelection? = .firstEnabled
  var listRows: [HarnessPluginRows.ListRowKind] = []
  var detailRows: [HarnessPluginRows.DetailRowKind] = []
  var registrationRows: [HarnessPluginRows.RegistrationRowKind] = []
  var selectionRows: [HarnessPluginRows.SelectionRowKind] = []
  var registration = HarnessPluginRegistrationState()
  var updateResult: HarnessPluginUpdateResult?
  var followedUpdate: HarnessPluginProgress?
  var lastRenderedDetail: String?
  private var lastDetailBannerSignature: [String] = []
  private var lastRenderedListError: String?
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
    observeCoordinator()
  }

  var trustActions: HarnessRepositoryTrustActions {
    HarnessRepositoryTrustActions(context: context, summary: summary, l10n: host.localization)
  }

  func group(named name: String) -> HarnessPluginGroup? {
    groups.first { $0.name == name }
  }

  func render(into palette: PaletteModel) -> Int? {
    let didFallBack = fallBackFromMissingPlugin()
    let selection = renderPage(into: palette)
    if didFallBack { host.focus() }
    return selection
  }

  private func renderPage(into palette: PaletteModel) -> Int? {
    switch page {
    case .list, .selection:
      if pendingClearQuery { palette.query = "" }
    case .registration:
      if pendingClearQuery { palette.query = registration.text }
      registration.text = palette.query
    case .detail, .repositoryTrust:
      palette.query = ""
    }
    pendingClearQuery = false
    palette.clearScrollEdgeRequest()
    switch page {
    case .list:
      return renderList(into: palette)
    case .detail(let name):
      return renderDetail(name: name, into: palette)
    case .registration:
      return renderRegistration(into: palette)
    case .selection:
      return renderSelection(into: palette)
    case .repositoryTrust:
      renderRepositoryTrust(into: palette)
      return nil
    }
  }

  private func renderList(into palette: PaletteModel) -> Int? {
    showUnseenRegistrationFailures()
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
    palette.hint = l10n.string(.settingsSubHintOpen)
    let built = HarnessPluginRows.buildList(
      HarnessPluginRows.ListInput(
        groups: groups, query: palette.query, view: catalog.full, config: config,
        workspaceId: context.workspaceId, errorMessage: errorMessage,
        canRegister: context.pluginCoordinator.canChangeRegistrations, l10n: l10n))
    listRows = built.kinds
    palette.rows = built.items
    if errorMessage != nil, errorMessage != lastRenderedListError {
      palette.requestScrollEdge(.top)
    }
    lastRenderedListError = errorMessage
    return takeSelection(kinds: built.kinds, items: built.items) { pending in
      if case .list(let kind) = pending { return kind }
      return nil
    }
  }

  private func renderDetail(name: String, into palette: PaletteModel) -> Int? {
    guard let group = group(named: name) else { return nil }
    let l10n = host.localization
    let coordinator = context.pluginCoordinator
    let registered = registeredPlugin(name)
    let changeable = group.replacesUser ? nil : registered
    followUpdate(of: name)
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
        registered: changeable, canChangeRegistration: coordinator.canChangeRegistrations,
        lastCheck: coordinator.lastChecks[name],
        updateProgress: coordinator.manualUpdates[name]?.progress, updateResult: updateResult,
        errorMessage: errorMessage, l10n: l10n))
    detailRows = built.kinds
    palette.rows = built.items
    palette.customBodyFocusesCard = built.items.isEmpty
    palette.hint = l10n.string(
      !built.items.contains(where: \.enabled)
        ? .settingsHarnessPluginDetailHintBack
        : changeable == nil
          ? .settingsHarnessPluginDetailHint : .settingsHarnessPluginDetailHintSource)
    let info = HarnessPluginDetailInfoModel(group: group, registered: registered, l10n: l10n)
    let copy = context.copyToClipboard
    palette.customBody = AnyView(
      HarnessPluginDetailInfoView(model: info, onCopyRaw: { copy($0) }))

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

  func takeSelection<Kind: Equatable>(
    kinds: [Kind], items: [PaletteModel.RowItem], match: (PendingSelection) -> Kind?
  ) -> Int? {
    guard let pending = pendingSelection else { return nil }
    pendingSelection = nil
    if let kind = match(pending), let index = kinds.firstIndex(of: kind), items[index].enabled {
      return index
    }
    return items.firstIndex(where: \.enabled)
  }

  func show(
    _ next: Page, selecting selection: PendingSelection = .firstEnabled, error: String? = nil
  ) {
    page = next
    errorMessage = error
    updateResult = nil
    lastRenderedListError = nil
    pendingClearQuery = true
    pendingSelection = selection
    host.requestRebuild(refocus: true)
  }

  func returnFromTrust(_ target: TrustReturn) {
    switch target {
    case .list: show(.list, selecting: .list(.untrustedGuide))
    case .detail(let name): show(.detail(name), selecting: .detail(.untrustedGuide))
    }
  }

  func reload() {
    (config, catalog) = summary.loadNow()
    groups = HarnessPluginGroup.groups(from: catalog.full)
  }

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

  private func handleExternalChange(_ kind: HarnessConfigChangeKind) {
    switch kind {
    case .databaseFault, .trust, .pluginEnablement, .pluginRegistration:
      reload()
      rebuildKeepingSelection()
    case .fallbackPriorities, .fallbackPriorityNotes, .reservedPools, .manualSelection,
      .defaultEfforts:
      break
    }
  }

  func rebuildKeepingSelection() {
    pendingSelection = pendingSelection ?? currentSelection
    host.requestRebuild(refocus: false)
  }

  private func observeCoordinator() {
    withObservationTracking {
      _ = context.pluginCoordinator.unseenRegistrationFailures
      _ = context.pluginCoordinator.lastChecks
      _ = context.pluginCoordinator.manualUpdates
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, self.listener != nil else { return }
          if self.showsCoordinatorState { self.rebuildKeepingSelection() }
          self.observeCoordinator()
        }
      }
    }
  }

  private var showsCoordinatorState: Bool {
    switch page {
    case .list: !context.pluginCoordinator.unseenRegistrationFailures.isEmpty
    case .detail: true
    case .registration, .selection, .repositoryTrust: false
    }
  }

  private func fallBackFromMissingPlugin() -> Bool {
    guard case .detail(let name) = page, group(named: name) == nil else { return false }
    page = .list
    pendingClearQuery = true
    pendingSelection = .firstEnabled
    return true
  }

  func willLeave() {
    leaveRegistration()
    followedUpdate = nil
    guard let listener else { return }
    summary.removeListener(listener)
    self.listener = nil
  }
}
