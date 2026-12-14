import SwiftUI

/// 役割の担当割り当て編集面（固定行）とモデル選択・自由入力面の描画・操作。
extension HarnessRolesSubpaletteController {
  func openAssignment(roleName: String, returnTo: AssignmentReturnTarget) {
    guard catalog.full.isConfigAvailable else { return }
    overviewError = nil
    detailError = nil
    assignmentError = nil
    pickerError = nil
    let scopeTab: HarnessRoleAssignmentRows.AssignmentScopeTab = .global
    page = .assignment(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    pendingSelectAssignmentEditRow = defaultAssignmentSelection(
      roleName: roleName, scopeTab: scopeTab)
    host.requestRebuild(refocus: true)
  }

  func leaveAssignment(roleName: String, returnTo: AssignmentReturnTarget) {
    assignmentError = nil
    pickerError = nil
    switch returnTo {
    case .list:
      page = .list(.assignments)
      pendingSelectAssignmentListRole = roleName
    case .detail(let identity):
      page = .detail(identity)
    }
    host.requestRebuild(refocus: true)
  }

  func leaveModelPicker(
    roleName: String,
    scopeTab: HarnessRoleAssignmentRows.AssignmentScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    pickerError = nil
    pendingClearQuery = true
    page = .assignment(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    pendingSelectAssignmentEditRow = .model
    host.requestRebuild(refocus: true)
  }

  func switchAssignmentScope(
    roleName: String,
    nextScope: HarnessRoleAssignmentRows.AssignmentScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    guard case .assignment(_, let currentScope, _) = page, currentScope != nextScope else {
      return
    }
    assignmentError = nil
    page = .assignment(roleName: roleName, scopeTab: nextScope, returnTo: returnTo)
    pendingSelectAssignmentEditRow = defaultAssignmentSelection(
      roleName: roleName, scopeTab: nextScope)
    host.requestRebuild(refocus: true)
  }

  func renderAssignment(
    roleName: String,
    scopeTab: HarnessRoleAssignmentRows.AssignmentScopeTab,
    into palette: PaletteModel
  ) -> Int? {
    let l10n = host.localization
    let safeRole = HarnessCatalogPresentation.safeDisplayName(roleName)
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    let currentAssignment =
      scopeTab == .global ? resolved.globalAssignment : resolved.workspaceOverride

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

    if let preferred = pendingSelectAssignmentEditRow {
      pendingSelectAssignmentEditRow = nil
      return assignmentEditRows.firstIndex(of: preferred)
    }
    return nil
  }

  func renderModelPicker(
    roleName: String,
    scopeTab: HarnessRoleAssignmentRows.AssignmentScopeTab,
    kind: HarnessAgentKind,
    into palette: PaletteModel
  ) -> Int? {
    let l10n = host.localization
    let safeRole = HarnessCatalogPresentation.safeDisplayName(roleName)
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    let currentAssignment =
      scopeTab == .global ? resolved.globalAssignment : resolved.workspaceOverride
    let currentModel = currentAssignment?.kind == kind ? currentAssignment?.model : nil
    let options = HarnessRoleAssignmentRows.sanitizedCachedOptions(
      from: context.cachedModelChoice(kind))

    palette.fieldVisible = true
    palette.fieldIsFilter = false
    palette.placeholder = l10n.string(.settingsHarnessModelPlaceholder)
    palette.segments = []
    palette.caption = ""
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.breadcrumb = l10n.format(.settingsHarnessModelCrumb, safeRole, kind.rawValue)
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

    if pendingSelectPickerInitial {
      pendingSelectPickerInitial = false
      return initialPickerSelection(currentModel: currentModel)
    }
    if pendingSelectPickerFirstEnabled {
      pendingSelectPickerFirstEnabled = false
      return built.items.firstIndex(where: \.enabled)
    }
    return nil
  }

  func activateAssignmentRow(
    roleName: String,
    scopeTab: HarnessRoleAssignmentRows.AssignmentScopeTab,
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
    scopeTab: HarnessRoleAssignmentRows.AssignmentScopeTab,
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
    scopeTab: HarnessRoleAssignmentRows.AssignmentScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    guard catalog.full.isConfigAvailable else { return }
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    let existing = scopeTab == .global ? resolved.globalAssignment : resolved.workspaceOverride
    guard existing != nil else { return }
    assignmentError = nil
    let scope: HarnessRoleAssignmentScope =
      scopeTab == .global ? .global : .workspace(context.workspaceId)
    do {
      try context.configStore.removeRoleAssignment(for: roleName, scope: scope)
      reloadCatalog()
      pendingSelectAssignmentEditRow = .inheritOrReset
    } catch {
      handleAssignmentWriteFailure(error, roleName: roleName, returnTo: returnTo)
    }
    host.requestRebuild(refocus: true)
  }

  func activateModelPickerRow(
    roleName: String,
    scopeTab: HarnessRoleAssignmentRows.AssignmentScopeTab,
    kind: HarnessAgentKind,
    returnTo: AssignmentReturnTarget
  ) {
    let idx = host.selectedIndex
    guard catalog.full.isConfigAvailable, modelPickerRows.indices.contains(idx) else { return }
    switch modelPickerRows[idx] {
    case .cliDefault:
      saveModel(nil, kind: kind, roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    case .currentCustom:
      leaveModelPicker(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    case .cachedOption(let value), .createCustom(let value):
      saveModel(value, kind: kind, roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    case .banner, .info:
      break
    }
  }

  private func selectCLI(
    _ kind: HarnessAgentKind,
    roleName: String,
    scopeTab: HarnessRoleAssignmentRows.AssignmentScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    let existing = scopeTab == .global ? resolved.globalAssignment : resolved.workspaceOverride
    guard existing?.kind != kind else { return }
    assignmentError = nil
    let scope: HarnessRoleAssignmentScope =
      scopeTab == .global ? .global : .workspace(context.workspaceId)
    do {
      try context.configStore.setRoleAssignment(
        HarnessRoleAssignment(kind: kind, model: nil), for: roleName, scope: scope)
      reloadCatalog()
      pendingSelectAssignmentEditRow = .cli(kind)
    } catch {
      handleAssignmentWriteFailure(error, roleName: roleName, returnTo: returnTo)
    }
    host.requestRebuild(refocus: true)
  }

  private func openModelPicker(
    roleName: String,
    scopeTab: HarnessRoleAssignmentRows.AssignmentScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    let current = scopeTab == .global ? resolved.globalAssignment : resolved.workspaceOverride
    guard let kind = current?.kind else { return }
    assignmentError = nil
    pickerError = nil
    pendingClearQuery = true
    pendingSelectPickerInitial = true
    page = .assignmentModelPicker(
      roleName: roleName, scopeTab: scopeTab, kind: kind, returnTo: returnTo)
    host.requestRebuild(refocus: true)
  }

  private func saveModel(
    _ model: String?,
    kind: HarnessAgentKind,
    roleName: String,
    scopeTab: HarnessRoleAssignmentRows.AssignmentScopeTab,
    returnTo: AssignmentReturnTarget
  ) {
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    let existing = scopeTab == .global ? resolved.globalAssignment : resolved.workspaceOverride
    if existing?.kind == kind && existing?.model == model {
      leaveModelPicker(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
      return
    }
    pickerError = nil
    let scope: HarnessRoleAssignmentScope =
      scopeTab == .global ? .global : .workspace(context.workspaceId)
    do {
      try context.configStore.setRoleAssignment(
        HarnessRoleAssignment(kind: kind, model: model), for: roleName, scope: scope)
      reloadCatalog()
      leaveModelPicker(roleName: roleName, scopeTab: scopeTab, returnTo: returnTo)
    } catch {
      handlePickerWriteFailure(error, roleName: roleName, returnTo: returnTo)
    }
  }

  private func handleAssignmentWriteFailure(
    _ error: Error, roleName: String, returnTo: AssignmentReturnTarget
  ) {
    let message = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
    if !context.configStore.isAvailable {
      reloadCatalog()
      overviewError = message
      assignmentError = nil
      pickerError = nil
      pendingClearQuery = true
      page = .list(returnTo == .list ? .assignments : .catalog)
      pendingSelectAssignmentListRole = roleName
    } else {
      assignmentError = message
    }
  }

  private func handlePickerWriteFailure(
    _ error: Error, roleName: String, returnTo: AssignmentReturnTarget
  ) {
    let message = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
    if !context.configStore.isAvailable {
      reloadCatalog()
      overviewError = message
      assignmentError = nil
      pickerError = nil
      pendingClearQuery = true
      page = .list(returnTo == .list ? .assignments : .catalog)
      pendingSelectAssignmentListRole = roleName
      host.requestRebuild(refocus: true)
    } else {
      pickerError = message
      host.requestRebuild(refocus: false)
    }
  }

  private func defaultAssignmentSelection(
    roleName: String, scopeTab: HarnessRoleAssignmentRows.AssignmentScopeTab
  ) -> HarnessRoleAssignmentRows.AssignmentEditRowKind {
    let resolved = configSnapshot.resolveRoleAssignment(
      for: roleName, workspaceId: context.workspaceId)
    let current = scopeTab == .global ? resolved.globalAssignment : resolved.workspaceOverride
    if let kind = current?.kind {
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
