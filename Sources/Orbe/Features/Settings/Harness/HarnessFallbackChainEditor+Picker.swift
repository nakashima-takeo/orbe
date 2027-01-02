import SwiftUI

@MainActor
extension HarnessFallbackChainEditor {
  func openPicker(_ mode: HarnessFallbackPickerRows.Mode) {
    writeError = nil
    pickerError = nil
    activeSubView = .picker(mode)
    pendingClearQuery = true
    pendingPickerSelection = .initial
    host.requestRebuild(refocus: true)
  }

  func renderPicker(_ mode: HarnessFallbackPickerRows.Mode, into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    palette.fieldVisible = true
    palette.fieldIsFilter = false
    palette.rightArrowNeedsCaretAtEnd = true
    palette.placeholder = l10n.string(.settingsHarnessFallbackPickerPlaceholder)
    palette.breadcrumb = l10n.string(.settingsHarnessFallbackPickerCrumb)
    palette.headerPills = []
    palette.segments = []
    palette.caption = ""
    palette.customBody = nil
    palette.customBodyFocusesCard = false
    palette.hint = l10n.string(.settingsHarnessFallbackPickerHint)

    let settings = host.effectiveWorkspaceSettings
    let catalog = context.modelCatalog(settings: settings)
    var result = HarnessFallbackPickerRows.build(
      HarnessFallbackPickerRows.Input(
        query: palette.query,
        chain: storedChain,
        mode: mode,
        catalog: catalog,
        probeStatuses: context.modelProbeStore?.statuses { efforts?.target(for: $0) } ?? [:],
        canFetchModels: context.modelProbeStore != nil,
        policy: context.fallbackPolicy(
          settings: settings, catalog: catalog),
        defaultEffort: { [efforts] in efforts?.current(kind: $0.kind, model: $0.model) },
        onOpenEfforts: { [weak self] in _ = self?.openEfforts(of: $0) },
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
    case .candidate(let key):
      return result.kinds.firstIndex { $0.optionKey == key }
        ?? HarnessFallbackPickerRows.initialSelection(result)
    case nil: return nil
    }
  }

  func activatePicker(at index: Int) {
    guard case .picker(let mode) = activeSubView, pickerKinds.indices.contains(index) else {
      return
    }
    switch pickerKinds[index] {
    case .option(let candidate), .create(let candidate):
      commit(candidate, mode: mode)
    case .current:
      closeSubView()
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
    var chain = storedChain
    if case .replace(let index) = mode, !chain.indices.contains(index) {
      closeSubView()
      return
    }
    guard !chain.contains(where: { $0.key == candidate.key }) else { return }
    let row: HarnessFallbackPriorityRows.RowKind
    switch mode {
    case .add:
      chain.append(candidate)
      row = .candidate(chain.count - 1)
    case .replace(let index):
      chain[index] = HarnessFallbackCandidate(
        kind: candidate.kind, model: candidate.model, note: chain[index].note)
      row = .candidate(index)
    }
    if save(chain, from: row, selecting: row) {
      activeSubView = .list
      pendingClearQuery = true
    }
    host.requestRebuild(refocus: true)
  }

  private func fetchModels(for kind: HarnessAgentKind) {
    guard let probeStore = context.modelProbeStore, fetchTasks[kind] == nil else { return }
    let command = host.effectiveWorkspaceSettings[SettingKeys.harnessAdapterCommand(for: kind)]
    let workspaceId = context.workspaceId
    let folder = context.folder
    fetchTasks[kind] = Task { [weak self] in
      _ = await probeStore.fetchModelsAfterInstall(
        for: kind, customAdapterCommand: .some(command), workspaceId: workspaceId, cwd: folder,
        condition: .modelsMissing)
      guard let self else { return }
      self.fetchTasks[kind] = nil
      if self.isObserving { self.host.requestRebuild(refocus: false) }
    }
  }
}
