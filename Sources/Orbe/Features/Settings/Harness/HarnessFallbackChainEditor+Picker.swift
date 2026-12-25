import SwiftUI

/// 優先順の検索ピッカー（追加・置換）の開閉・描画・確定と、モデル候補の取得。
@MainActor
extension HarnessFallbackChainEditor {
  /// ピッカーを開いていて、その編集先（設定 DB・この保存先の優先順・置換する候補）が今もあるか。
  var isPickerOpen: Bool {
    guard let pickerMode, context.configStore.isAvailable,
      let chain = storedChain(in: context.configStore.snapshot())
    else { return false }
    if case .replace(let index) = pickerMode { return chain.indices.contains(index) }
    return true
  }

  /// 描画の最初に呼ぶ。外部の変更で編集先を失ったピッカーを閉じて一覧へ焦点を戻し、検索欄の消去要求を処理する。
  /// ピッカーを描くなら `true`。
  func beginRender(into palette: PaletteModel) -> Bool {
    if pickerMode != nil, !isPickerOpen {
      dismissPicker()
      palette.focus()
    }
    if pendingClearQuery {
      pendingClearQuery = false
      palette.query = ""
    }
    return pickerMode != nil
  }

  func openPicker(_ mode: HarnessFallbackPickerRows.Mode) {
    writeError = nil
    pickerError = nil
    pickerMode = mode
    pendingClearQuery = true
    pendingPickerSelection = .initial
    host.requestRebuild(refocus: true)
  }

  /// ピッカーを閉じて一覧へ戻る（`Esc`・現在値の確定）。
  func closePicker() {
    guard pickerMode != nil else { return }
    dismissPicker()
    host.requestRebuild(refocus: true)
  }

  /// 開いていた候補の位置（無くなっていれば最寄りの行）を次の一覧の描画で選ぶ。
  private func dismissPicker() {
    guard let mode = pickerMode else { return }
    pickerMode = nil
    pickerError = nil
    pendingClearQuery = true
    guard let chain = storedChain(in: context.configStore.snapshot()) else {
      pendingListRow = .createOverride
      return
    }
    switch mode {
    case .replace(let index) where !chain.isEmpty:
      pendingListRow = .candidate(min(index, chain.count - 1))
    case .add, .replace:
      pendingListRow = .add
    }
  }

  func renderPicker(into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    palette.fieldVisible = true
    palette.fieldIsFilter = false
    palette.placeholder = l10n.string(.settingsHarnessFallbackPickerPlaceholder)
    palette.breadcrumb = l10n.string(.settingsHarnessFallbackPickerCrumb)
    palette.headerPills = []
    palette.segments = []
    palette.caption = ""
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.hint = l10n.string(.settingsHarnessFallbackPickerHint)

    var result = HarnessFallbackPickerRows.build(
      HarnessFallbackPickerRows.Input(
        query: palette.query,
        chain: storedChain(in: context.configStore.snapshot()) ?? [],
        mode: pickerMode ?? .add,
        catalog: context.modelCatalog(settings: host.effectiveWorkspaceSettings),
        probeStatuses: context.modelProbeStore?.statusByKind ?? [:],
        canFetchModels: context.modelProbeStore != nil,
        policy: context.fallbackPolicy(conditions: conditions(), adapterStatuses: nil),
        l10n: l10n))
    if let pickerError {
      result.kinds.insert(.info, at: 0)
      result.items.insert(
        PaletteModel.RowItem(label: pickerError, enabled: false, failure: true), at: 0)
    }
    pickerKinds = result.kinds
    palette.rows = result.items

    defer { pendingPickerSelection = nil }
    switch pendingPickerSelection {
    case .initial: return HarnessFallbackPickerRows.initialSelection(result)
    case .firstEnabled: return result.items.firstIndex(where: \.enabled)
    case nil: return nil
    }
  }

  func activatePicker(at index: Int) {
    guard let mode = pickerMode, pickerKinds.indices.contains(index) else { return }
    switch pickerKinds[index] {
    case .option(let candidate), .create(let candidate):
      commit(candidate, mode: mode)
    case .current:
      closePicker()
    case .fetch(let kind):
      fetchModels(for: kind)
    case .header, .info:
      break
    }
  }

  func pickerQueryChanged() {
    pickerError = nil
    pendingPickerSelection = .firstEnabled
    host.requestRebuild(refocus: false)
  }

  private func commit(
    _ candidate: HarnessFallbackCandidate, mode: HarnessFallbackPickerRows.Mode
  ) {
    guard var chain = storedChain(in: context.configStore.snapshot()),
      !chain.contains(candidate)
    else { return }
    let row: HarnessFallbackPriorityRows.RowKind
    switch mode {
    case .add:
      chain.append(candidate)
      row = .candidate(chain.count - 1)
    case .replace(let index):
      guard chain.indices.contains(index) else { return }
      chain[index] = candidate
      row = .candidate(index)
    }
    if save(chain, scope: storeScope, from: row, selecting: row) {
      pickerMode = nil
      pendingClearQuery = true
    }
    host.requestRebuild(refocus: true)
  }

  private func fetchModels(for kind: HarnessAgentKind) {
    guard let probeStore = context.modelProbeStore, fetchTasks[kind] == nil else { return }
    let command = host.effectiveWorkspaceSettings[SettingKeys.harnessAdapterCommand(for: kind)]
    fetchTasks[kind] = Task { [weak self] in
      _ = await probeStore.fetchModelsAfterInstall(
        for: kind, customAdapterCommand: .some(command), force: false)
      guard let self else { return }
      self.fetchTasks[kind] = nil
      if self.isObserving { self.host.requestRebuild(refocus: false) }
    }
  }
}
