import SwiftUI

/// 役割一覧（`定義・信頼` / `割り当て`）・詳細確認・不在信頼面の描画と信頼操作。
extension HarnessRolesSubpaletteController {
  func renderList(tab: ListTab, into palette: PaletteModel) -> Int? {
    let pending = pendingSelection
    pendingSelection = nil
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
      return resolveCatalogSelection(pending: pending, items: built.items)
    case .assignments:
      palette.hint = l10n.string(.settingsHarnessRoleAssignHint)
      let built = HarnessRoleRows.buildAssignmentsList(
        full: full, configSnapshot: configSnapshot, context: context,
        overviewError: overviewError, l10n: l10n)
      assignmentListRows = built.kinds
      catalogRows = []
      palette.rows = built.items
      return resolveAssignmentListSelection(pending: pending, items: built.items)
    }
  }

  func renderDetail(entry: HarnessRoleCatalogEntry, into palette: PaletteModel) {
    let safeName = HarnessCatalogPresentation.safeDisplayName(entry.name)
    let recorded = entry.source == .repository ? trustedDigest(for: entry.name) : nil
    let detailModel = HarnessRoleDetailModel(
      entry: entry, trustedDigest: recorded,
      priority: configSnapshot.resolveRoleFallbackPriority(
        for: entry.name, workspaceId: context.workspaceId),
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
        onCopyRawText: { [context] raw in context.copyToClipboard(raw) }))
    palette.hint = host.localization.string(detailModel.detailHintKey)
  }

  func renderAbsentTrust(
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
    palette.hint = l10n.string(.settingsHarnessSharedDetailHintRevoke)
  }

  func switchListTab(_ next: ListTab) {
    guard case .list(let current) = page, current != next else { return }
    let anchorName = selectedListRoleName(for: current)
    overviewError = nil
    page = .list(next)
    pendingSelection =
      switch next {
      case .catalog: .catalogTabAnchor(anchorName)
      case .assignments: .assignmentListRole(anchorName)
      }
    host.requestRebuild(refocus: true)
  }

  func openSelectedListRow(tab: ListTab) -> Bool {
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

  func trustRole(_ entry: HarnessRoleCatalogEntry) {
    guard catalog.full.isConfigAvailable, entry.canTrust,
      let scope = catalog.full.repositoryTarget?.scope, let digest = entry.digestSHA256
    else { return }
    performTrustMutation(fallbackRow: .role(entry.identity)) {
      try context.configStore.setTrust(
        scope: scope, kind: .role, name: entry.name, digestSHA256: digest)
    }
  }

  func revokeTrust(name: String, returnToListOnSuccess: Bool) {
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

  func returnToList(
    tab: ListTab, selectingCatalog row: HarnessRoleRows.CatalogRowKind? = nil
  ) {
    detailError = nil
    page = .list(tab)
    pendingSelection = row.map(PendingSelection.catalogRow)
    host.requestRebuild(refocus: true)
  }

  private func resetNonInputChrome(into palette: PaletteModel) {
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.segments = []
    palette.caption = ""
    palette.headerPills = [context.targetHeaderPill(l10n: host.localization)]
  }

  private func prepareDetailChrome(displayName: String, into palette: PaletteModel) {
    pendingSelection = nil
    resetNonInputChrome(into: palette)
    palette.rows = []
    palette.breadcrumb = host.localization.format(.settingsHarnessRoleDetailCrumb, displayName)
    palette.customBodyFocusesCard = true
  }

  private func resolveCatalogSelection(
    pending: PendingSelection?, items: [PaletteModel.RowItem]
  ) -> Int? {
    switch pending {
    case .catalogRow(let target):
      return catalogRows.firstIndex(of: target) ?? items.firstIndex(where: \.enabled) ?? 0
    case .catalogTabAnchor(let roleName):
      if let roleName {
        if let active = catalog.full.roles.first(where: { $0.name == roleName && $0.isActive }),
          let idx = catalogRows.firstIndex(of: .role(active.identity))
        {
          return idx
        }
        if let first = catalog.full.roles.first(where: { $0.name == roleName }),
          let idx = catalogRows.firstIndex(of: .role(first.identity))
        {
          return idx
        }
        if let idx = catalogRows.firstIndex(of: .absentTrust(roleName)) {
          return idx
        }
      }
      return items.firstIndex(where: \.enabled) ?? 0
    default:
      return nil
    }
  }

  private func resolveAssignmentListSelection(
    pending: PendingSelection?, items: [PaletteModel.RowItem]
  ) -> Int? {
    guard case .assignmentListRole(let roleName) = pending else { return nil }
    if let roleName,
      let idx = assignmentListRows.firstIndex(of: .roleName(roleName)),
      items.indices.contains(idx), items[idx].enabled
    {
      return idx
    }
    return items.firstIndex(where: \.enabled) ?? 0
  }

  private func selectedListRoleName(for tab: ListTab) -> String? {
    let idx = host.selectedIndex
    guard host.isRowEnabled(at: idx) else { return nil }
    switch tab {
    case .catalog:
      guard catalogRows.indices.contains(idx) else { return nil }
      switch catalogRows[idx] {
      case .role(let identity): return identity.name
      case .absentTrust(let name): return name
      case .banner, .sectionHeader, .empty: return nil
      }
    case .assignments:
      guard assignmentListRows.indices.contains(idx) else { return nil }
      if case .roleName(let name) = assignmentListRows[idx] { return name }
      return nil
    }
  }

  private func openCatalogPage(_ next: Page) {
    overviewError = nil
    detailError = nil
    page = next
    host.requestRebuild(refocus: true)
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
        recoverFromBrokenDatabase(
          message: message, targetTab: .catalog, selection: .catalogRow(fallbackRow))
      } else {
        detailError = message
      }
    }
    host.requestRebuild(refocus: true)
  }
}
