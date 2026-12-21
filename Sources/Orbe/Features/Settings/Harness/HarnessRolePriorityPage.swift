import SwiftUI

/// 役割 1 件のモデル優先順の編集面（グローバル ⇄ この workspace）。プラグイン詳細とローカル単発が共用する。
/// 戻り先の決定は親が持ち、ここはピッカーの開閉・行操作・スコープ切替・描画だけを持つ。
@MainActor
final class HarnessRolePriorityPage {
  let role: String
  let editor: HarnessFallbackChainEditor
  private(set) var scope: SettingsScope = .global
  private(set) var rows: [HarnessFallbackPriorityRows.RowKind?] = []
  private let context: HarnessSettingsContext
  private let host: SettingsSubpaletteHost
  private var selectsFirstEnabled = true

  /// 書込で設定 DB の破損が分かったとき（親が理由を保持して上位の画面へ戻る）。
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

  var isPickerOpen: Bool {
    editor.pickerMode != nil && context.configStore.isAvailable
  }

  func stop() {
    editor.stop()
  }

  /// 開いているピッカーを閉じる。閉じたら `true`（親は 1 段戻らない）。
  func closePicker() -> Bool {
    guard editor.pickerMode != nil else { return false }
    editor.closePicker()
    return true
  }

  // MARK: - 描画

  func render(into palette: PaletteModel) -> Int? {
    editor.scope = scope
    if isPickerOpen {
      return editor.renderPicker(into: palette)
    }
    editor.applyPendingQueryClear(to: palette)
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

  // MARK: - キー操作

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

  /// `→` は候補の置換と追加にだけ潜る。上書きの作成・解除は `Enter` だけで実行する。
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
