import SwiftUI

@MainActor
final class HarnessRolePriorityPage {
  let role: String
  let editor: HarnessFallbackChainEditor
  private(set) var scope: SettingsScope = .global
  private(set) var rows: [HarnessFallbackPriorityRows.RowKind?] = []
  private let context: HarnessSettingsContext
  private let host: SettingsSubpaletteHost
  private var selectsFirstEnabled = true

  init(
    role: String, context: HarnessSettingsContext, host: SettingsSubpaletteHost,
    onDatabaseBroken: @escaping (String) -> Void
  ) {
    self.role = role
    self.context = context
    self.host = host
    editor = HarnessFallbackChainEditor(
      target: .role(role), context: context, host: host,
      conditions: { [weak host] in
        host?.effectiveWorkspaceSettings ?? EffectiveSettings(SettingsLayer())
      })
    editor.onDatabaseBroken = onDatabaseBroken
    editor.start()
  }

  var isPickerOpen: Bool { editor.isPickerOpen }

  func stop() {
    editor.stop()
  }

  func closePicker() -> Bool {
    guard editor.pickerMode != nil else { return false }
    editor.closePicker()
    return true
  }

  func render(into palette: PaletteModel) -> Int? {
    editor.scope = scope
    if editor.beginRender(into: palette) {
      return editor.renderPicker(into: palette)
    }
    palette.query = ""
    palette.clearScrollEdgeRequest()
    let l10n = host.localization
    let config = context.configStore.snapshot()

    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.caption = l10n.string(.settingsHarnessRolePriorityCaption)
    palette.breadcrumb = l10n.format(
      .settingsHarnessRolePriorityCrumb, HarnessPluginRows.safeName(role))
    palette.headerPills = [PaletteModel.HeaderPill(label: context.sanitizedWorkspaceName)]
    palette.segments = segments(config: config)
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
    rows = kinds
    palette.rows = items

    if let row = editor.takePendingListRow(), let index = kinds.firstIndex(of: row) {
      return index
    }
    guard selectsFirstEnabled else { return nil }
    selectsFirstEnabled = false
    return items.firstIndex(where: \.enabled)
  }

  private func segments(config: HarnessConfigSnapshot) -> [PaletteModel.Segment] {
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

  private var selectedRow: HarnessFallbackPriorityRows.RowKind? {
    let index = host.selectedIndex
    guard rows.indices.contains(index) else { return nil }
    return rows[index]
  }

  func activate() {
    if isPickerOpen {
      editor.activatePicker(at: host.selectedIndex)
    } else if let row = selectedRow {
      editor.activate(row)
    }
  }

  func right() -> Bool {
    guard !isPickerOpen, let row = selectedRow,
      row != .info, row != .createOverride, row != .clearOverride
    else { return false }
    editor.activate(row)
    return true
  }

  func move(up: Bool) -> Bool {
    guard !isPickerOpen, let row = selectedRow else { return false }
    return editor.moveSelected(row, up: up)
  }

  func delete() {
    guard !isPickerOpen, let row = selectedRow else { return }
    editor.delete(row)
  }

  func toggleScope() -> Bool {
    guard !isPickerOpen else { return false }
    switchScope(to: scope == .global ? .workspace : .global)
    return true
  }

  func tapSegment(_ index: Int) {
    guard !isPickerOpen else { return }
    switchScope(to: index == 0 ? .global : .workspace)
  }

  func queryChanged() {
    guard isPickerOpen else { return }
    editor.pickerQueryChanged()
  }

  private func switchScope(to next: SettingsScope) {
    guard next != scope else { return }
    scope = next
    selectsFirstEnabled = true
    host.requestRebuild(refocus: true)
  }
}
