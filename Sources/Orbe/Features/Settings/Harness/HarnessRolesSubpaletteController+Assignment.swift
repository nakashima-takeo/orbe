import SwiftUI

/// 役割の優先順の編集面（`‹ 役割 / <name>`・グローバル ⇄ この workspace）と共通ピッカーの描画・操作。
extension HarnessRolesSubpaletteController {
  func openAssignment(roleName: String, returnTo: AssignmentReturnTarget) {
    guard catalog.full.isConfigAvailable else { return }
    overviewError = nil
    detailError = nil
    assignmentEditor?.stop()
    let editor = HarnessFallbackChainEditor(
      target: .role(roleName), context: context, host: host,
      conditions: { [weak host] in
        host?.effectiveWorkspaceSettings ?? EffectiveSettings(SettingsLayer())
      })
    editor.onDatabaseBroken = { [weak self] message in
      self?.recoverFromBrokenDatabase(message: message, roleName: roleName, returnTo: returnTo)
    }
    editor.start()
    assignmentEditor = editor
    page = .assignment(roleName: roleName, scopeTab: .global, returnTo: returnTo)
    pendingSelection = .assignmentInitial
    host.requestRebuild(refocus: true)
  }

  func leaveAssignment(roleName: String, returnTo: AssignmentReturnTarget) {
    assignmentEditor?.stop()
    assignmentEditor = nil
    configSnapshot = context.configStore.snapshot()
    switch returnTo {
    case .list:
      page = .list(.assignments)
      pendingSelection = .assignmentListRole(roleName)
    case .detail(let identity):
      page = .detail(identity)
    }
    host.requestRebuild(refocus: true)
  }

  func switchAssignmentScope(
    roleName: String,
    nextScope: ScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    guard case .assignment(_, let currentScope, _) = page, currentScope != nextScope else {
      return
    }
    page = .assignment(roleName: roleName, scopeTab: nextScope, returnTo: returnTo)
    pendingSelection = .assignmentInitial
    host.requestRebuild(refocus: true)
  }

  func renderAssignment(
    roleName: String,
    scopeTab: ScopeTab,
    into palette: PaletteModel
  ) -> Int? {
    guard let editor = assignmentEditor else { return nil }
    editor.scope = scopeTab.settingsScope
    if editor.pickerMode != nil {
      return editor.renderPicker(into: palette)
    }
    editor.applyPendingQueryClear(to: palette)
    let pending = pendingSelection
    pendingSelection = nil
    if pendingClearQuery {
      pendingClearQuery = false
      palette.query = ""
    }
    let l10n = host.localization
    let config = context.configStore.snapshot()
    configSnapshot = config

    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.caption = ""
    palette.breadcrumb = l10n.format(
      .settingsHarnessRolePriorityCrumb, HarnessCatalogPresentation.safeDisplayName(roleName))
    palette.headerPills = [PaletteModel.HeaderPill(label: context.sanitizedWorkspaceName)]
    palette.segments = scopeSegments(roleName: roleName, scopeTab: scopeTab, config: config)
    palette.hint = l10n.string(.settingsHarnessFallbackHint)

    var kinds: [HarnessFallbackPriorityRows.RowKind?] = [nil]
    var items = [
      PaletteModel.RowItem(
        label: l10n.string(.settingsHarnessFallbackSecPriority), chevron: false, enabled: false,
        sectionHeader: true)
    ]
    if let error = editor.writeError {
      kinds.append(nil)
      items.append(PaletteModel.RowItem(label: error, enabled: false, failure: true))
    }
    let built = editor.buildList(config: config)
    kinds += built.kinds.map(Optional.some)
    items += built.items
    assignmentRows = kinds
    palette.rows = items

    if let row = editor.takePendingListRow(), let index = kinds.firstIndex(of: row) {
      return index
    }
    if case .assignmentInitial = pending {
      return items.firstIndex(where: \.enabled)
    }
    return nil
  }

  var selectedAssignmentRow: HarnessFallbackPriorityRows.RowKind? {
    let index = host.selectedIndex
    guard assignmentRows.indices.contains(index) else { return nil }
    return assignmentRows[index]
  }

  func activateAssignmentRow() {
    guard let editor = assignmentEditor else { return }
    if editor.pickerMode != nil {
      editor.activatePicker(at: host.selectedIndex)
    } else if let row = selectedAssignmentRow {
      editor.activate(row)
    }
  }

  /// `→` は候補の詳細（置換ピッカー）と追加にだけ潜る。上書きの作成・解除は `Enter` だけで実行する。
  func rightArrowAssignmentRow() -> Bool {
    guard !isAssignmentPickerOpen, let row = selectedAssignmentRow,
      row != .info, row != .createOverride, row != .clearOverride
    else { return false }
    assignmentEditor?.activate(row)
    return true
  }

  func moveSelectedAssignmentRow(up: Bool) -> Bool {
    guard case .assignment = page, !isAssignmentPickerOpen, let row = selectedAssignmentRow,
      let editor = assignmentEditor
    else { return false }
    return editor.moveSelected(row, up: up)
  }

  private func scopeSegments(
    roleName: String, scopeTab: ScopeTab, config: HarnessConfigSnapshot
  ) -> [PaletteModel.Segment] {
    let l10n = host.localization
    let fallback = config.fallback
    let hasGlobal = !(fallback.globalRoleChains[roleName] ?? []).isEmpty
    let hasWorkspace = fallback.workspaceRoleChains[context.workspaceId]?[roleName] != nil
    return [
      PaletteModel.Segment(
        label: l10n.string(.settingsHarnessRoleGlobalLabel),
        indicator: hasGlobal ? .saved : .none,
        active: scopeTab == .global),
      PaletteModel.Segment(
        label: l10n.string(.settingsHarnessRoleWsLabel),
        indicator: hasWorkspace ? .saved : .none,
        active: scopeTab == .workspace),
    ]
  }
}
