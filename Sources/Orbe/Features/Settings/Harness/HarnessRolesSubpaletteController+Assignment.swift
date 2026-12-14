import SwiftUI

/// 役割の担当割り当て編集面（固定行）とモデル選択・自由入力面の描画・操作。
extension HarnessRolesSubpaletteController {
  func openAssignment(roleName: String, returnTo: AssignmentReturnTarget) {
    guard catalog.full.isConfigAvailable else { return }
    overviewError = nil
    detailError = nil
    assignmentError = nil
    pickerError = nil
    let scopeTab: ScopeTab = .global
    page = .assignment(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    pendingSelection = .assignmentEditRow(
      defaultAssignmentSelection(roleName: roleName, scopeTab: scopeTab))
    host.requestRebuild(refocus: true)
  }

  func leaveAssignment(roleName: String, returnTo: AssignmentReturnTarget) {
    assignmentError = nil
    pickerError = nil
    switch returnTo {
    case .list:
      page = .list(.assignments)
      pendingSelection = .assignmentListRole(roleName)
    case .detail(let identity):
      page = .detail(identity)
    }
    host.requestRebuild(refocus: true)
  }

  func leaveModelPicker(
    roleName: String,
    scopeTab: ScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    pickerError = nil
    pendingClearQuery = true
    page = .assignment(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    pendingSelection = .assignmentEditRow(.model)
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
    assignmentError = nil
    page = .assignment(roleName: roleName, scopeTab: nextScope, returnTo: returnTo)
    pendingSelection = .assignmentEditRow(
      defaultAssignmentSelection(roleName: roleName, scopeTab: nextScope))
    host.requestRebuild(refocus: true)
  }

  func renderAssignment(
    roleName: String,
    scopeTab: ScopeTab,
    into palette: PaletteModel
  ) -> Int? {
    let pending = pendingSelection
    pendingSelection = nil
    let l10n = host.localization
    let safeRole = HarnessCatalogPresentation.safeDisplayName(roleName)
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    let currentAssignment = scopeTab.assignment(in: resolved)

    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.breadcrumb = l10n.format(.settingsHarnessAssignCrumb, safeRole)
    palette.headerPills = [PaletteModel.HeaderPill(label: context.sanitizedWorkspaceName)]
    palette.segments = HarnessRoleAssignmentRows.buildScopeSegments(
      resolved: resolved, scopeTab: scopeTab, l10n: l10n)
    palette.caption = HarnessRoleAssignmentRows.buildAssignmentCaption(
      resolved: resolved, l10n: l10n)
    palette.hint = l10n.string(
      currentAssignment != nil ? .settingsHarnessAssignHintReset : .settingsHarnessAssignHint)

    let built = HarnessRoleAssignmentRows.buildAssignment(
      HarnessRoleAssignmentRows.AssignmentInput(
        resolved: resolved,
        scopeTab: scopeTab,
        isConfigAvailable: catalog.full.isConfigAvailable,
        cachedOptionCount: { [context] kind in
          HarnessRoleAssignmentRows.sanitizedCachedOptions(from: context.cachedModelChoice(kind))
            .count
        },
        assignmentError: assignmentError,
        l10n: l10n))
    assignmentEditRows = built.kinds
    palette.rows = built.items

    if case .assignmentEditRow(let preferred) = pending {
      return assignmentEditRows.firstIndex(of: preferred)
    }
    return nil
  }

  func renderModelPicker(
    roleName: String,
    scopeTab: ScopeTab,
    kind: HarnessAgentKind,
    into palette: PaletteModel
  ) -> Int? {
    let pending = pendingSelection
    pendingSelection = nil
    let l10n = host.localization
    let safeRole = HarnessCatalogPresentation.safeDisplayName(roleName)
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    let currentAssignment = scopeTab.assignment(in: resolved)
    let currentModel = currentAssignment?.kind == kind ? currentAssignment?.model : nil
    let options = HarnessRoleAssignmentRows.sanitizedCachedOptions(
      from: context.cachedModelChoice(kind))

    palette.fieldVisible = true
    palette.fieldIsFilter = false
    palette.placeholder = l10n.string(.settingsHarnessModelPlaceholder)
    palette.segments = []
    palette.caption = l10n.format(.settingsHarnessModelCaption, safeRole)
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.breadcrumb = l10n.format(.settingsHarnessModelCrumb, kind.rawValue)
    let scopeLabel = l10n.string(
      scopeTab == .global ? .settingsHarnessRoleGlobalLabel : .settingsHarnessRoleWsLabel)
    palette.headerPills = [
      PaletteModel.HeaderPill(label: scopeLabel, accent: scopeTab == .workspace)
    ]
    palette.hint = l10n.string(.settingsHarnessModelHint)

    let built = HarnessRoleAssignmentRows.buildModelPicker(
      HarnessRoleAssignmentRows.ModelPickerInput(
        query: palette.query,
        currentModel: currentModel,
        options: options,
        pickerError: pickerError,
        l10n: l10n))
    modelPickerRows = built.kinds
    palette.rows = built.items

    switch pending {
    case .modelPickerInitial:
      return initialPickerSelection(currentModel: currentModel)
    case .modelPickerFirstEnabled:
      return built.items.firstIndex(where: \.enabled)
    case .modelPickerRow(let rowKind):
      return modelPickerRows.firstIndex(of: rowKind) ?? built.items.firstIndex(where: \.enabled)
    default:
      return nil
    }
  }

  func activateAssignmentRow(
    roleName: String,
    scopeTab: ScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    let idx = host.selectedIndex
    guard catalog.full.isConfigAvailable, assignmentEditRows.indices.contains(idx) else { return }
    switch assignmentEditRows[idx] {
    case .inheritOrReset:
      resetAssignment(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    case .cli(let kind):
      selectCLI(kind, roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    case .model:
      openModelPicker(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    case .banner, .sectionHeader:
      break
    }
  }

  func rightArrowAssignmentRow(
    roleName: String,
    scopeTab: ScopeTab,
    returnTo: AssignmentReturnTarget
  ) -> Bool {
    let idx = host.selectedIndex
    guard catalog.full.isConfigAvailable,
      assignmentEditRows.indices.contains(idx),
      case .model = assignmentEditRows[idx]
    else { return false }
    openModelPicker(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    return true
  }

  func resetAssignment(
    roleName: String,
    scopeTab: ScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    guard catalog.full.isConfigAvailable else { return }
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    guard scopeTab.assignment(in: resolved) != nil else { return }
    let retryRow: HarnessRoleAssignmentRows.AssignmentEditRowKind =
      assignmentEditRows.indices.contains(host.selectedIndex)
      ? assignmentEditRows[host.selectedIndex] : .inheritOrReset
    assignmentError = nil
    do {
      try context.configStore.removeRoleAssignment(
        for: roleName, scope: scopeTab.storeScope(workspaceId: context.workspaceId))
      reloadCatalog()
      pendingSelection = .assignmentEditRow(.inheritOrReset)
    } catch {
      handleAssignmentWriteFailure(
        error, roleName: roleName, retryRow: retryRow, returnTo: returnTo)
    }
    host.requestRebuild(refocus: true)
  }

  func activateModelPickerRow(
    roleName: String,
    scopeTab: ScopeTab,
    kind: HarnessAgentKind,
    returnTo: AssignmentReturnTarget
  ) {
    let idx = host.selectedIndex
    guard catalog.full.isConfigAvailable, modelPickerRows.indices.contains(idx) else { return }
    let rowKind = modelPickerRows[idx]
    switch rowKind {
    case .cliDefault, .cachedOption, .createCustom:
      saveModel(
        for: rowKind, kind: kind, roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    case .currentCustom:
      leaveModelPicker(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    case .banner, .info:
      break
    }
  }

  private func selectCLI(
    _ kind: HarnessAgentKind,
    roleName: String,
    scopeTab: ScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    guard scopeTab.assignment(in: resolved)?.kind != kind else { return }
    assignmentError = nil
    do {
      try context.configStore.setRoleAssignment(
        HarnessRoleAssignment(kind: kind, model: nil), for: roleName,
        scope: scopeTab.storeScope(workspaceId: context.workspaceId))
      reloadCatalog()
      pendingSelection = .assignmentEditRow(.cli(kind))
    } catch {
      handleAssignmentWriteFailure(
        error, roleName: roleName, retryRow: .cli(kind), returnTo: returnTo)
    }
    host.requestRebuild(refocus: true)
  }

  private func openModelPicker(
    roleName: String,
    scopeTab: ScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    guard let kind = scopeTab.assignment(in: resolved)?.kind else { return }
    assignmentError = nil
    pickerError = nil
    pendingClearQuery = true
    pendingSelection = .modelPickerInitial
    page = .assignmentModelPicker(
      roleName: roleName, scopeTab: scopeTab, kind: kind, returnTo: returnTo)
    host.requestRebuild(refocus: true)
  }

  private func saveModel(
    for rowKind: HarnessRoleAssignmentRows.ModelPickerRowKind,
    kind: HarnessAgentKind,
    roleName: String,
    scopeTab: ScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    let model: String?
    switch rowKind {
    case .cliDefault:
      model = nil
    case .cachedOption(let value), .createCustom(let value):
      model = value
    case .currentCustom, .banner, .info:
      return
    }
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    let existing = scopeTab.assignment(in: resolved)
    if existing?.kind == kind && existing?.model == model {
      leaveModelPicker(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
      return
    }
    pickerError = nil
    do {
      try context.configStore.setRoleAssignment(
        HarnessRoleAssignment(kind: kind, model: model), for: roleName,
        scope: scopeTab.storeScope(workspaceId: context.workspaceId))
      reloadCatalog()
      leaveModelPicker(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    } catch {
      handlePickerWriteFailure(
        error, roleName: roleName, retryRow: rowKind, returnTo: returnTo)
    }
  }

  private func handleAssignmentWriteFailure(
    _ error: Error,
    roleName: String,
    retryRow: HarnessRoleAssignmentRows.AssignmentEditRowKind,
    returnTo: AssignmentReturnTarget
  ) {
    let message = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
    if !context.configStore.isAvailable {
      recoverFromBrokenDatabase(message: message, roleName: roleName, returnTo: returnTo)
    } else {
      assignmentError = message
      pendingSelection = .assignmentEditRow(retryRow)
    }
  }

  private func handlePickerWriteFailure(
    _ error: Error,
    roleName: String,
    retryRow: HarnessRoleAssignmentRows.ModelPickerRowKind,
    returnTo: AssignmentReturnTarget
  ) {
    let message = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
    if !context.configStore.isAvailable {
      recoverFromBrokenDatabase(message: message, roleName: roleName, returnTo: returnTo)
      host.requestRebuild(refocus: true)
    } else {
      pickerError = message
      pendingSelection = .modelPickerRow(retryRow)
      host.requestRebuild(refocus: false)
    }
  }

  private func defaultAssignmentSelection(
    roleName: String, scopeTab: ScopeTab
  ) -> HarnessRoleAssignmentRows.AssignmentEditRowKind {
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    if let kind = scopeTab.assignment(in: resolved)?.kind {
      return .cli(kind)
    }
    return .inheritOrReset
  }

  private func initialPickerSelection(currentModel: String?) -> Int? {
    if let currentModel {
      if let idx = modelPickerRows.firstIndex(of: .cachedOption(currentModel)) {
        return idx
      }
      if let idx = modelPickerRows.firstIndex(of: .currentCustom(currentModel)) {
        return idx
      }
    }
    return modelPickerRows.firstIndex(of: .cliDefault)
  }
}
