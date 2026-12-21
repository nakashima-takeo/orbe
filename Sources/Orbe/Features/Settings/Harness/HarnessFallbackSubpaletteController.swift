import SwiftUI

/// 設定パレット「ハーネスのフォールバック」（全体の優先順と切替条件 2 項目）。スコープはパレット全体の
/// スコープと同じ 1 つで、上段（設定 DB）と下段（`settings.json`）をまとめて切り替える。設定 DB が使えない
/// ときは上段だけを編集不可にし、下段は編集できる。
@MainActor
final class HarnessFallbackSubpaletteController: SettingsSubpaletteController {
  let id: SettingsSubpaletteID = .harnessFallback

  enum Row: Equatable {
    case header
    case banner
    case chain(HarnessFallbackPriorityRows.RowKind)
    case threshold
    case overage
  }

  private let host: SettingsSubpaletteHost
  private let context: HarnessSettingsContext?
  private let editor: HarnessFallbackChainEditor?
  private var rows: [Row] = []
  private var pendingRow: Row?
  private var isFirstRender = true
  private var databaseError: String?

  init(host: SettingsSubpaletteHost, context: HarnessSettingsContext?) {
    self.host = host
    self.context = context
    self.editor = context.map { context in
      HarnessFallbackChainEditor(
        target: .global, context: context, host: host,
        conditions: { [weak host] in
          host?.values.effective ?? EffectiveSettings(SettingsLayer())
        })
    }
    editor?.scope = host.scope
    editor?.onDatabaseBroken = { [weak self] message in self?.databaseError = message }
    editor?.start()
  }

  private var isPriorityEditable: Bool { context?.configStore.isAvailable == true }

  func render(into palette: PaletteModel) -> Int? {
    editor?.scope = host.scope
    if isPickerOpen, let editor {
      return editor.renderPicker(into: palette)
    }
    editor?.applyPendingQueryClear(to: palette)
    let l10n = host.localization
    palette.fieldVisible = false
    palette.fieldIsFilter = false
    palette.placeholder = ""
    palette.segments = []
    palette.caption = l10n.string(.settingsHarnessFallbackCaption)
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.breadcrumb = l10n.string(.settingsHarnessFallbackBreadcrumb)
    syncChrome(into: palette)

    var kinds: [Row] = []
    var items: [PaletteModel.RowItem] = []
    func append(_ row: Row, _ item: PaletteModel.RowItem) {
      kinds.append(row)
      items.append(item)
    }
    append(.header, sectionHeader(l10n.string(.settingsHarnessFallbackSecPriority)))
    if let editor, isPriorityEditable, let config = context?.configStore.snapshot() {
      if let error = editor.writeError {
        append(.banner, PaletteModel.RowItem(label: error, enabled: false, failure: true))
      }
      let built = editor.buildList(config: config)
      kinds += built.kinds.map(Row.chain)
      items += built.items
    } else {
      append(
        .banner,
        PaletteModel.RowItem(
          label: databaseError ?? l10n.string(.settingsHarnessFallbackDbUnavailableRow),
          enabled: false, failure: true))
    }
    append(.header, sectionHeader(l10n.string(.settingsHarnessFallbackSecAuto)))
    append(.threshold, conditionRow(.harnessFallbackThreshold))
    append(.overage, conditionRow(.harnessFallbackOverage))
    rows = kinds
    palette.rows = items

    if let pending = editor?.takePendingListRow(), let index = rows.firstIndex(of: .chain(pending))
    {
      return index
    }
    if let pendingRow {
      self.pendingRow = nil
      return rows.firstIndex(of: pendingRow)
    }
    if isFirstRender {
      isFirstRender = false
      return items.firstIndex(where: \.enabled)
    }
    return nil
  }

  func syncChrome(into palette: PaletteModel) {
    guard !isPickerOpen else { return }
    let l10n = host.localization
    let scope = host.scope
    palette.headerPills = [
      PaletteModel.HeaderPill(
        label: l10n.string(scope == .global ? .settingsScopeGlobal : .settingsScopeWorkspace),
        accent: scope == .workspace && hasWorkspaceOverride,
        onTap: { [weak host] in host?.toggleScope() },
        help: l10n.string(.settingsHarnessFallbackScopeHelp))
    ]
    palette.hint = l10n.string(.settingsHarnessFallbackHint)
  }

  /// この workspace が優先順または切替条件 2 項目のいずれかを上書きしているか。
  private var hasWorkspaceOverride: Bool {
    if host.values.overridesHarnessFallbackConditions { return true }
    guard let context, context.configStore.isAvailable else { return false }
    return context.configStore.snapshot().fallback.workspaceChains[context.workspaceId] != nil
  }

  private var selectedRow: Row? {
    rows.indices.contains(host.selectedIndex) ? rows[host.selectedIndex] : nil
  }

  /// 設定 DB が使えなくなったらピッカーは開いていても一覧として扱う。
  private var isPickerOpen: Bool { editor?.pickerMode != nil && isPriorityEditable }

  func handleActivate() {
    if isPickerOpen {
      editor?.activatePicker(at: host.selectedIndex)
      return
    }
    switch selectedRow {
    case .chain(let row): editor?.activate(row)
    case .threshold: cycleThreshold()
    case .overage: toggleOverage()
    case .header, .banner, nil: break
    }
  }

  func handleRight() -> Bool {
    guard !isPickerOpen else { return false }
    switch selectedRow {
    case .chain(.info), .chain(.createOverride), .chain(.clearOverride), .header, .banner, nil:
      return false
    case .chain, .threshold, .overage:
      handleActivate()
      return true
    }
  }

  func handleLeft() {
    guard !isPickerOpen else { return }
    host.returnToRoot()
  }

  func handleEscape() -> Bool {
    guard isPickerOpen else { return false }
    editor?.closePicker()
    return true
  }

  func handleDelete() {
    guard !isPickerOpen else { return }
    switch selectedRow {
    case .chain(let row): editor?.delete(row)
    case .threshold: clearCondition(.harnessFallbackThreshold, row: .threshold)
    case .overage: clearCondition(.harnessFallbackOverage, row: .overage)
    case .header, .banner, nil: break
    }
  }

  func handleTab(forward: Bool) -> Bool {
    guard !isPickerOpen else { return false }
    host.toggleScope()
    return true
  }

  func handleOptionUp() -> Bool { moveSelected(up: true) }
  func handleOptionDown() -> Bool { moveSelected(up: false) }

  func handleQueryChange() {
    guard isPickerOpen else { return }
    editor?.pickerQueryChanged()
  }

  func willLeave() {
    editor?.stop()
  }

  private func moveSelected(up: Bool) -> Bool {
    guard !isPickerOpen, case .chain(let row) = selectedRow, let editor else { return false }
    return editor.moveSelected(row, up: up)
  }

  private func cycleThreshold() {
    let next = host.values.effHarnessFallbackThreshold.nextCycled
    host.applySetting(SettingChange(SettingKeys.harnessFallbackThreshold, next), scope: host.scope)
    pendingRow = .threshold
    host.requestRebuild(refocus: false)
  }

  private func toggleOverage() {
    let next = host.values.effHarnessFallbackOverage.toggled
    host.applySetting(SettingChange(SettingKeys.harnessFallbackOverage, next), scope: host.scope)
    pendingRow = .overage
    host.requestRebuild(refocus: false)
  }

  private func clearCondition(_ id: SettingID, row: Row) {
    let values = host.values
    guard values.scope == .workspace, values.isOverriddenByWorkspace(id) else { return }
    host.applySetting(values.clearChange(for: id), scope: .workspace)
    pendingRow = row
    host.requestRebuild(refocus: false)
  }

  private func conditionRow(_ id: SettingID) -> PaletteModel.RowItem {
    let l10n = host.localization
    let values = host.values
    let descriptor = SettingsRegistry.descriptor(id)
    let label = l10n.string(descriptor.labelKey)
    let value = values.effectiveValue(id).map { descriptor.display($0, l10n) } ?? ""
    let inherited = values.scope == .workspace && !values.isOverriddenByWorkspace(id)
    let note =
      inherited
      ? l10n.string(.settingsInheritedNote) : values.workspaceOverrideNote(descriptor, l10n)
    let content = HarnessSettingsRowContent(
      title: label, meta: note, trailingMeta: value, inherited: inherited, showsChevron: false)
    return PaletteModel.RowItem(
      label: label + "  " + value, inherited: inherited, customContent: AnyView(content))
  }

  private func sectionHeader(_ title: String) -> PaletteModel.RowItem {
    PaletteModel.RowItem(label: title, chevron: false, enabled: false, sectionHeader: true)
  }
}
