import SwiftUI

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

  private let context: HarnessSettingsContext
  private let host: SettingsSubpaletteHost
  private let editor: HarnessFallbackChainEditor
  private var rows: [Row] = []
  private var pendingRow: Row?
  private var isFirstRender = true
  private var databaseError: String?

  init(context: HarnessSettingsContext, host: SettingsSubpaletteHost) {
    self.context = context
    self.host = host
    self.editor = HarnessFallbackChainEditor(context: context, host: host)
    editor.onDatabaseBroken = { [weak self] message in self?.databaseError = message }
    editor.start()
  }

  func render(into palette: PaletteModel) -> Int? {
    if editor.beginRender(into: palette) {
      return editor.renderPicker(into: palette)
    }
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
    if context.configStore.isAvailable {
      if let error = editor.writeError {
        append(.banner, PaletteModel.RowItem(label: error, enabled: false, failure: true))
      }
      let built = editor.buildList()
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

    if let pending = editor.takePendingListRow(), let index = rows.firstIndex(of: .chain(pending)) {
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
    guard !editor.isPickerOpen else { return }
    let l10n = host.localization
    palette.headerPills = [
      PaletteModel.HeaderPill(label: l10n.string(.harnessAdapterAppWidePill))
    ]
    palette.hint = l10n.string(.settingsHarnessFallbackHint)
  }

  private var selectedRow: Row? {
    rows.indices.contains(host.selectedIndex) ? rows[host.selectedIndex] : nil
  }

  func handleActivate() {
    if editor.isPickerOpen {
      editor.activatePicker(at: host.selectedIndex)
      return
    }
    switch selectedRow {
    case .chain(let row): editor.activate(row)
    case .threshold: cycleThreshold()
    case .overage: toggleOverage()
    case .header, .banner, nil: break
    }
  }

  func handleRight() -> Bool {
    guard !editor.isPickerOpen else { return false }
    switch selectedRow {
    case .chain(.info), .header, .banner, nil:
      return false
    case .chain, .threshold, .overage:
      handleActivate()
      return true
    }
  }

  func handleLeft() {
    guard !editor.isPickerOpen else { return }
    host.returnToRoot()
  }

  func handleEscape() -> Bool {
    guard editor.isPickerOpen else { return false }
    editor.closePicker()
    return true
  }

  func handleDelete() {
    guard !editor.isPickerOpen else { return }
    switch selectedRow {
    case .chain(let row): editor.delete(row)
    case .threshold, .overage, .header, .banner, nil: break
    }
  }

  func handleOptionUp() -> Bool { moveSelected(up: true) }
  func handleOptionDown() -> Bool { moveSelected(up: false) }

  func handleQueryChange() {
    guard editor.isPickerOpen else { return }
    editor.pickerQueryChanged()
  }

  func willLeave() {
    editor.stop()
  }

  private func moveSelected(up: Bool) -> Bool {
    guard !editor.isPickerOpen, case .chain(let row) = selectedRow else { return false }
    return editor.moveSelected(row, up: up)
  }

  private func cycleThreshold() {
    let next = host.values.effHarnessFallbackThreshold.nextCycled
    host.applySetting(SettingChange(SettingKeys.harnessFallbackThreshold, next), scope: .global)
    pendingRow = .threshold
    host.requestRebuild(refocus: false)
  }

  private func toggleOverage() {
    let next = host.values.effHarnessFallbackOverage.toggled
    host.applySetting(SettingChange(SettingKeys.harnessFallbackOverage, next), scope: .global)
    pendingRow = .overage
    host.requestRebuild(refocus: false)
  }

  private func conditionRow(_ id: SettingID) -> PaletteModel.RowItem {
    let l10n = host.localization
    let descriptor = SettingsRegistry.descriptor(id)
    let label = l10n.string(descriptor.labelKey)
    let value = host.values.effectiveValue(id).map { descriptor.display($0, l10n) } ?? ""
    let content = HarnessSettingsRowContent(title: label, trailingMeta: value)
    return PaletteModel.RowItem(label: label + "  " + value, customContent: AnyView(content))
  }

  private func sectionHeader(_ title: String) -> PaletteModel.RowItem {
    PaletteModel.RowItem(label: title, chevron: false, enabled: false, sectionHeader: true)
  }
}
