import SwiftUI

/// プラグインの役割の優先順の編集面（グローバル ⇄ この workspace）と共通ピッカーの描画・操作。
extension HarnessPluginsSubpaletteController {
  var isRolePickerOpen: Bool {
    rolePriorityEditor?.pickerMode != nil && context.configStore.isAvailable
  }

  func openRolePriority(plugin: String, role: String) {
    guard context.configStore.isAvailable else { return }
    let editor = HarnessFallbackChainEditor(
      target: .role(role), context: context, host: host,
      conditions: { [weak host] in
        host?.effectiveWorkspaceSettings ?? EffectiveSettings(SettingsLayer())
      })
    editor.onDatabaseBroken = { [weak self] _ in
      guard let self else { return }
      self.reload()
      self.enforceInvariants()
      self.host.requestRebuild(refocus: true)
    }
    editor.start()
    rolePriorityEditor = editor
    show(.rolePriority(plugin: plugin, role: role, scope: .global))
  }

  func switchRoleScope(plugin: String, role: String, to scope: SettingsScope) {
    guard case .rolePriority(_, _, let current) = page, current != scope else { return }
    page = .rolePriority(plugin: plugin, role: role, scope: scope)
    pendingSelection = .firstEnabled
    host.requestRebuild(refocus: true)
  }

  func renderRolePriority(
    plugin: String, role: String, scope: SettingsScope, into palette: PaletteModel
  ) -> Int? {
    guard let editor = rolePriorityEditor else { return nil }
    editor.scope = scope
    if isRolePickerOpen {
      return editor.renderPicker(into: palette)
    }
    editor.applyPendingQueryClear(to: palette)
    pendingClearQuery = false
    palette.query = ""
    palette.clearScrollEdgeRequest()
    let l10n = host.localization
    let config = context.configStore.snapshot()

    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.caption = l10n.string(.settingsHarnessPluginRoleCaption)
    palette.breadcrumb = l10n.format(
      .settingsHarnessPluginRoleCrumb, HarnessPluginRows.safeName(role))
    palette.headerPills = [PaletteModel.HeaderPill(label: context.sanitizedWorkspaceName)]
    palette.segments = scopeSegments(role: role, scope: scope, config: config)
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
    priorityRows = kinds
    palette.rows = items

    if let row = editor.takePendingListRow(), let index = kinds.firstIndex(of: row) {
      return index
    }
    guard pendingSelection != nil else { return nil }
    pendingSelection = nil
    return items.firstIndex(where: \.enabled)
  }

  private var selectedPriorityRow: HarnessFallbackPriorityRows.RowKind? {
    let index = host.selectedIndex
    guard priorityRows.indices.contains(index) else { return nil }
    return priorityRows[index]
  }

  func activateRolePriorityRow() {
    guard let editor = rolePriorityEditor else { return }
    if isRolePickerOpen {
      editor.activatePicker(at: host.selectedIndex)
    } else if let row = selectedPriorityRow {
      editor.activate(row)
    }
  }

  /// `→` は候補の置換と追加にだけ潜る。上書きの作成・解除は `Enter` だけで実行する。
  func rightArrowRolePriorityRow() -> Bool {
    guard !isRolePickerOpen, let row = selectedPriorityRow,
      row != .info, row != .createOverride, row != .clearOverride
    else { return false }
    rolePriorityEditor?.activate(row)
    return true
  }

  func moveRolePriorityRow(up: Bool) -> Bool {
    guard case .rolePriority = page, !isRolePickerOpen, let row = selectedPriorityRow,
      let editor = rolePriorityEditor
    else { return false }
    return editor.moveSelected(row, up: up)
  }

  func deleteRolePriorityRow() {
    guard !isRolePickerOpen, let row = selectedPriorityRow else { return }
    rolePriorityEditor?.delete(row)
  }

  private func scopeSegments(
    role: String, scope: SettingsScope, config: HarnessConfigSnapshot
  ) -> [PaletteModel.Segment] {
    let l10n = host.localization
    let fallback = config.fallback
    let hasGlobal = !(fallback.globalRoleChains[role] ?? []).isEmpty
    let hasWorkspace = fallback.workspaceRoleChains[context.workspaceId]?[role] != nil
    return [
      PaletteModel.Segment(
        label: l10n.string(.settingsScopeGlobal), indicator: hasGlobal ? .saved : .none,
        active: scope == .global),
      PaletteModel.Segment(
        label: l10n.string(.settingsScopeWorkspace), indicator: hasWorkspace ? .saved : .none,
        active: scope == .workspace),
    ]
  }
}
