import SwiftUI

/// 設定パレット「役割」サブパレット（定義・信頼 ⇄ 割り当て＋詳細＋割り当て編集＋モデル選択）のコントローラ。
@MainActor
final class HarnessRolesSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessRoles

  typealias ScopeTab = HarnessRoleAssignmentRows.AssignmentScopeTab

  enum ListTab: Int, CaseIterable { case catalog, assignments }

  enum AssignmentReturnTarget: Equatable {
    case list
    case detail(HarnessRoleIdentity)
  }

  enum Page: Equatable {
    case list(ListTab)
    case detail(HarnessRoleIdentity)
    case absentTrust(String)
    case assignment(roleName: String, scopeTab: ScopeTab, returnTo: AssignmentReturnTarget)
    case assignmentModelPicker(
      roleName: String, scopeTab: ScopeTab, kind: HarnessAgentKind,
      returnTo: AssignmentReturnTarget)
  }

  let context: HarnessSettingsContext
  let summarySession: HarnessCatalogSummarySession
  let host: SettingsSubpaletteHost

  var page: Page = .list(.catalog)
  var configSnapshot: HarnessConfigSnapshot
  var catalog: HarnessCatalog
  var catalogRows: [HarnessRoleRows.CatalogRowKind] = []
  var assignmentListRows: [HarnessRoleRows.AssignmentListRowKind] = []
  var assignmentEditRows: [HarnessRoleAssignmentRows.AssignmentEditRowKind] = []
  var modelPickerRows: [HarnessRoleAssignmentRows.ModelPickerRowKind] = []
  var overviewError: String?
  var detailError: String?
  var assignmentError: String?
  var pickerError: String?
  var pendingSelectCatalogRow: HarnessRoleRows.CatalogRowKind?
  var pendingSelectAssignmentListRole: String?
  var pendingSelectAssignmentEditRow: HarnessRoleAssignmentRows.AssignmentEditRowKind?
  var pendingClearQuery = false
  var pendingSelectPickerInitial = false
  var pendingSelectPickerFirstEnabled = false

  init(
    context: HarnessSettingsContext,
    summarySession: HarnessCatalogSummarySession,
    host: SettingsSubpaletteHost
  ) {
    self.context = context
    self.summarySession = summarySession
    self.host = host
    let config = context.configStore.snapshot()
    self.configSnapshot = config
    self.catalog = context.loadFullCatalog(config: config)
    summarySession.update(from: self.catalog.full)
  }

  func render(into palette: PaletteModel) -> Int? {
    if pendingClearQuery {
      pendingClearQuery = false
      palette.query = ""
    }
    switch page {
    case .list(let tab): return renderList(tab: tab, into: palette)
    case .detail(let id):
      guard let entry = roleEntry(for: id) else { return fallbackToCatalogList(into: palette) }
      renderDetail(entry: entry, into: palette)
      return nil
    case .absentTrust(let name):
      guard catalog.full.isConfigAvailable, let digest = trustedDigest(for: name) else {
        return fallbackToCatalogList(into: palette)
      }
      renderAbsentTrust(name: name, recordedDigest: digest, into: palette)
      return nil
    case .assignment(let role, let scope, _):
      return renderAssignment(roleName: role, scopeTab: scope, into: palette)
    case .assignmentModelPicker(let role, let scope, let kind, _):
      return renderModelPicker(roleName: role, scopeTab: scope, kind: kind, into: palette)
    }
  }

  private func fallbackToCatalogList(into palette: PaletteModel) -> Int? {
    page = .list(.catalog)
    return renderList(tab: .catalog, into: palette)
  }

  func handleActivate() {
    switch page {
    case .list(let tab):
      _ = openSelectedListRow(tab: tab)
    case .detail(let identity):
      guard let entry = roleEntry(for: identity) else { return }
      if catalog.full.isConfigAvailable && entry.canTrust {
        trustRole(entry)
      } else if canEditAssignment(for: entry) {
        openAssignment(roleName: entry.name, returnTo: .detail(identity))
      }
    case .absentTrust:
      break
    case .assignment(let roleName, let scopeTab, let returnTo):
      activateAssignmentRow(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    case .assignmentModelPicker(let roleName, let scopeTab, let kind, let returnTo):
      activateModelPickerRow(
        roleName: roleName, scopeTab: scopeTab, kind: kind, returnTo: returnTo)
    }
  }

  func handleRight() -> Bool {
    switch page {
    case .list(let tab): return openSelectedListRow(tab: tab)
    case .detail(let identity):
      guard let entry = roleEntry(for: identity), canEditAssignment(for: entry) else {
        return false
      }
      openAssignment(roleName: entry.name, returnTo: .detail(identity))
      return true
    case .absentTrust, .assignmentModelPicker: return false
    case .assignment(let roleName, let scopeTab, let returnTo):
      return rightArrowAssignmentRow(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    }
  }

  func handleLeft() {
    switch page {
    case .list: host.returnToRoot()
    case .detail(let id): returnToList(tab: .catalog, selectingCatalog: .role(id))
    case .absentTrust(let name): returnToList(tab: .catalog, selectingCatalog: .absentTrust(name))
    case .assignment(let role, _, let ret): leaveAssignment(roleName: role, returnTo: ret)
    case .assignmentModelPicker: break
    }
  }

  func handleEscape() -> Bool {
    switch page {
    case .list: return false
    case .detail(let id):
      returnToList(tab: .catalog, selectingCatalog: .role(id))
    case .absentTrust(let name):
      returnToList(tab: .catalog, selectingCatalog: .absentTrust(name))
    case .assignment(let role, _, let ret):
      leaveAssignment(roleName: role, returnTo: ret)
    case .assignmentModelPicker(let role, let scope, _, let ret):
      leaveModelPicker(roleName: role, scopeTab: scope, returnTo: ret)
    }
    return true
  }

  func handleDelete() {
    switch page {
    case .list, .assignmentModelPicker: break
    case .detail(let identity):
      guard identity.source == .repository else { return }
      revokeTrust(name: identity.name, returnToListOnSuccess: false)
    case .absentTrust(let name): revokeTrust(name: name, returnToListOnSuccess: true)
    case .assignment(let roleName, let scopeTab, let returnTo):
      resetAssignment(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    }
  }

  func handleTab(forward: Bool) -> Bool {
    switch page {
    case .list(let tab):
      switchListTab(tab == .catalog ? .assignments : .catalog)
      return true
    case .assignment(let roleName, let scopeTab, let returnTo):
      switchAssignmentScope(
        roleName: roleName, nextScope: scopeTab == .global ? .workspace : .global,
        returnTo: returnTo)
      return true
    case .detail, .absentTrust, .assignmentModelPicker: return false
    }
  }

  func handleTapSegment(_ index: Int) {
    switch page {
    case .list:
      if let tab = ListTab(rawValue: index) { switchListTab(tab) }
    case .assignment(let role, _, let ret):
      if let next = ScopeTab(rawValue: index) {
        switchAssignmentScope(roleName: role, nextScope: next, returnTo: ret)
      }
    case .detail, .absentTrust, .assignmentModelPicker: break
    }
  }

  func handleQueryChange() {
    guard case .assignmentModelPicker = page else { return }
    pickerError = nil
    pendingSelectPickerFirstEnabled = true
    host.requestRebuild(refocus: false)
  }

  func reloadCatalog() {
    let config = context.configStore.snapshot()
    configSnapshot = config
    catalog = context.loadFullCatalog(config: config)
    summarySession.update(from: catalog.full)
  }

  func roleEntry(for identity: HarnessRoleIdentity) -> HarnessRoleCatalogEntry? {
    catalog.full.roles.first { $0.identity == identity }
  }

  func trustedDigest(for name: String) -> String? {
    guard let scope = catalog.full.repositoryTarget?.scope else { return nil }
    return configSnapshot.trustedDigest(scope: scope, kind: .role, name: name)
  }

  func canEditAssignment(for entry: HarnessRoleCatalogEntry) -> Bool {
    catalog.full.isConfigAvailable && HarnessCatalogIdentifier.isValidRoleName(entry.name)
  }
}

extension HarnessRolesSubpaletteController {
  private func resetNonInputChrome(into palette: PaletteModel) {
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.segments = []
    palette.caption = ""
    palette.headerPills = [context.targetHeaderPill(l10n: host.localization)]
  }

  private func renderList(tab: ListTab, into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    let full = catalog.full
    resetNonInputChrome(into: palette)
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.breadcrumb = l10n.string(.settingsHarnessRoleBreadcrumb)
    palette.segments = HarnessRoleRows.buildListSegments(
      full: full, configSnapshot: configSnapshot,
      workspaceId: context.workspaceId, activeTab: tab, l10n: l10n)

    switch tab {
    case .catalog:
      palette.hint = l10n.string(.settingsHarnessRoleListHint)
      let built = HarnessRoleRows.buildCatalogList(
        full: full, configSnapshot: configSnapshot, context: context,
        overviewError: overviewError, l10n: l10n)
      catalogRows = built.kinds
      assignmentListRows = []
      palette.rows = built.items
      defer { pendingSelectCatalogRow = nil }
      return pendingSelectCatalogRow.flatMap { catalogRows.firstIndex(of: $0) }
    case .assignments:
      palette.hint = l10n.string(.settingsHarnessRoleAssignHint)
      let built = HarnessRoleRows.buildAssignmentsList(
        full: full, configSnapshot: configSnapshot, context: context,
        overviewError: overviewError, l10n: l10n)
      assignmentListRows = built.kinds
      catalogRows = []
      palette.rows = built.items
      defer { pendingSelectAssignmentListRole = nil }
      return pendingSelectAssignmentListRole.flatMap {
        assignmentListRows.firstIndex(of: .roleName($0))
      }
    }
  }

  private func prepareDetailChrome(displayName: String, into palette: PaletteModel) {
    resetNonInputChrome(into: palette)
    palette.rows = []
    palette.breadcrumb = host.localization.format(.settingsHarnessRoleDetailCrumb, displayName)
    palette.customBodyFocusesCard = true
  }

  private func renderDetail(entry: HarnessRoleCatalogEntry, into palette: PaletteModel) {
    let safeName = HarnessCatalogPresentation.safeDisplayName(entry.name)
    let recorded = entry.source == .repository ? trustedDigest(for: entry.name) : nil
    let detailModel = HarnessRoleDetailModel(
      entry: entry, trustedDigest: recorded,
      isConfigAvailable: catalog.full.isConfigAvailable, errorMessage: detailError)

    prepareDetailChrome(displayName: safeName, into: palette)
    palette.customBody = AnyView(
      HarnessRoleDetailView(
        model: detailModel,
        onTrust: { [weak self] in self?.trustRole(entry) },
        onRevoke: { [weak self] in
          self?.revokeTrust(name: entry.name, returnToListOnSuccess: false)
        },
        onOpenAssignment: { [weak self] in
          self?.openAssignment(roleName: entry.name, returnTo: .detail(entry.identity))
        },
        onCopyRawBody: { [context] raw in context.copyToClipboard(raw) }))
    palette.hint = host.localization.string(detailModel.detailHintKey)
  }

  private func renderAbsentTrust(
    name: String, recordedDigest: String, into palette: PaletteModel
  ) {
    let l10n = host.localization
    let safeName = HarnessCatalogPresentation.safeDisplayName(name)
    prepareDetailChrome(displayName: safeName, into: palette)
    palette.customBody = AnyView(
      HarnessAbsentTrustDetailView(
        displayName: safeName, note: l10n.string(.settingsHarnessRoleAbsentNote),
        recordedDigest: recordedDigest, errorMessage: detailError,
        onRevoke: { [weak self] in self?.revokeTrust(name: name, returnToListOnSuccess: true) }))
    palette.hint = l10n.string(.settingsHarnessCatRevokeOnlyHint)
  }

  private func switchListTab(_ next: ListTab) {
    guard case .list(let current) = page, current != next else { return }
    overviewError = nil
    page = .list(next)
    host.requestRebuild(refocus: true)
  }

  private func openSelectedListRow(tab: ListTab) -> Bool {
    let idx = host.selectedIndex
    switch tab {
    case .catalog:
      guard catalogRows.indices.contains(idx) else { return false }
      switch catalogRows[idx] {
      case .role(let id): openCatalogPage(.detail(id))
      case .absentTrust(let name): openCatalogPage(.absentTrust(name))
      case .banner, .sectionHeader, .empty: return false
      }
      return true
    case .assignments:
      guard assignmentListRows.indices.contains(idx), host.isRowEnabled(at: idx),
        case .roleName(let roleName) = assignmentListRows[idx]
      else { return false }
      openAssignment(roleName: roleName, returnTo: .list)
      return true
    }
  }

  private func openCatalogPage(_ next: Page) {
    overviewError = nil
    detailError = nil
    page = next
    host.requestRebuild(refocus: true)
  }

  private func trustRole(_ entry: HarnessRoleCatalogEntry) {
    guard catalog.full.isConfigAvailable, entry.canTrust,
      let scope = catalog.full.repositoryTarget?.scope, let digest = entry.digestSHA256
    else { return }
    performTrustMutation(fallbackRow: .role(entry.identity)) {
      try context.configStore.setTrust(
        scope: scope, kind: .role, name: entry.name, digestSHA256: digest)
    }
  }

  private func revokeTrust(name: String, returnToListOnSuccess: Bool) {
    guard catalog.full.isConfigAvailable,
      let scope = catalog.full.repositoryTarget?.scope, trustedDigest(for: name) != nil
    else { return }
    let fallback: HarnessRoleRows.CatalogRowKind =
      returnToListOnSuccess
      ? .absentTrust(name) : .role(HarnessRoleIdentity(name: name, source: .repository))
    performTrustMutation(fallbackRow: fallback, returnToListOnSuccess: returnToListOnSuccess) {
      try context.configStore.revokeTrust(scope: scope, kind: .role, name: name)
    }
  }

  private func performTrustMutation(
    fallbackRow: HarnessRoleRows.CatalogRowKind,
    returnToListOnSuccess: Bool = false,
    operation: () throws -> Void
  ) {
    detailError = nil
    do {
      try operation()
      reloadCatalog()
      if returnToListOnSuccess { page = .list(.catalog) }
    } catch {
      let message = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
      if !context.configStore.isAvailable {
        reloadCatalog()
        overviewError = message
        detailError = nil
        page = .list(.catalog)
        pendingSelectCatalogRow = fallbackRow
      } else {
        detailError = message
      }
    }
    host.requestRebuild(refocus: true)
  }

  private func returnToList(
    tab: ListTab, selectingCatalog row: HarnessRoleRows.CatalogRowKind? = nil
  ) {
    detailError = nil
    page = .list(tab)
    pendingSelectCatalogRow = row
    host.requestRebuild(refocus: true)
  }
}
