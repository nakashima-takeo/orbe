import Observation
import SwiftUI

@MainActor
final class HarnessFallbackChainEditor {
  let context: HarnessSettingsContext
  let host: SettingsSubpaletteHost

  var activeSubView = ActiveSubView.list
  var writeError: String?
  var onDatabaseBroken: (String) -> Void = { _ in }

  var pickerKinds: [HarnessFallbackPickerRows.RowKind] = []
  var pickerError: String?
  var pendingListRow: HarnessFallbackPriorityRows.RowKind?
  var pendingPickerSelection: PickerSelection?
  var pendingClearQuery = false
  private(set) var isObserving = false
  var fetchTasks: [HarnessAgentKind: Task<Void, Never>] = [:]

  enum ActiveSubView {
    case list
    case picker(HarnessFallbackPickerRows.Mode)
    case efforts(EffortList)
    case note(HarnessFallbackNoteEditorModel)
  }

  enum PickerSelection {
    case initial
    case firstEnabled
    case candidate(HarnessFallbackCandidateKey)
  }

  init(context: HarnessSettingsContext, host: SettingsSubpaletteHost) {
    self.context = context
    self.host = host
  }

  var conditions: EffectiveSettings { EffectiveSettings(host.values.global) }

  var storedChain: [HarnessFallbackCandidate] {
    context.configStore.snapshot().globalFallbackPriority
  }

  func start() {
    guard !isObserving else { return }
    isObserving = true
    observe()
  }

  func stop() {
    isObserving = false
    fetchTasks.values.forEach { $0.cancel() }
    fetchTasks = [:]
  }

  private func observe() {
    guard isObserving else { return }
    withObservationTracking {
      _ = context.policySignals.revision
      _ = context.modelProbeStore?.statusByKind
      _ = context.modelProbeStore?.cacheRevision
      _ = context.modelProbeStore?.effortCatalog.candidates
      _ = context.configStore.defaultEfforts
    } onChange: { [weak self] in
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          guard let self, self.isObserving else { return }
          self.host.requestRebuild(refocus: false)
          self.observe()
        }
      }
    }
  }

  func buildList() -> HarnessFallbackPriorityRows.BuildResult {
    let catalog = context.modelCatalog(settings: host.effectiveWorkspaceSettings)
    let statuses = Dictionary(
      uniqueKeysWithValues: catalog.entries.map { ($0.kind, $0.adapterStatus) })
    let policy = context.fallbackPolicy(conditions: conditions, adapterStatuses: statuses)
    return HarnessFallbackPriorityRows.build(
      HarnessFallbackPriorityRows.Input(
        chain: storedChain,
        policy: policy,
        savedEffort: { [weak self] in self?.savedEffort(of: $0) },
        l10n: host.localization,
        onEditNote: { [weak self] index in self?.openNoteEditor(at: index) },
        onMove: { [weak self] index, delta in self?.move(index, by: delta) },
        onRemove: { [weak self] index in self?.remove(index) }))
  }

  func takePendingListRow() -> HarnessFallbackPriorityRows.RowKind? {
    defer { pendingListRow = nil }
    return pendingListRow
  }

  func beginRender(into palette: PaletteModel) {
    if !isActiveSubViewValid {
      dismissSubView()
      palette.focus()
    }
    if pendingClearQuery {
      pendingClearQuery = false
      palette.query = ""
    }
  }

  private var isActiveSubViewValid: Bool {
    switch activeSubView {
    case .list: true
    case .picker(let mode): isPickerValid(mode)
    case .efforts(let list): isPickerValid(list.pickerMode)
    case .note(let model):
      context.configStore.isAvailable && storedChain.contains { $0.key == model.targetKey }
    }
  }

  private func isPickerValid(_ mode: HarnessFallbackPickerRows.Mode) -> Bool {
    guard context.configStore.isAvailable else { return false }
    return switch mode {
    case .add: true
    case .replace(let index): storedChain.indices.contains(index)
    }
  }

  func closeSubView() {
    if case .list = activeSubView { return }
    dismissSubView()
    host.requestRebuild(refocus: true)
  }

  private func dismissSubView() {
    let chain = storedChain
    let origin: Int?
    switch activeSubView {
    case .list: return
    case .picker(let mode): origin = mode.replacedIndex
    case .efforts(let list): origin = list.pickerMode.replacedIndex
    case .note(let model): origin = chain.firstIndex { $0.key == model.targetKey } ?? chain.count
    }
    activeSubView = .list
    pickerError = nil
    pendingClearQuery = true
    if let origin, !chain.isEmpty {
      pendingListRow = .candidate(min(origin, chain.count - 1))
    } else {
      pendingListRow = .add
    }
  }

  func activate(_ row: HarnessFallbackPriorityRows.RowKind) {
    switch row {
    case .candidate(let index): openPicker(.replace(index))
    case .add: openPicker(.add)
    case .info: break
    }
  }

  func moveSelected(_ row: HarnessFallbackPriorityRows.RowKind, up: Bool) -> Bool {
    guard case .candidate(let index) = row else { return false }
    move(index, by: up ? -1 : 1)
    return true
  }

  func delete(_ row: HarnessFallbackPriorityRows.RowKind) {
    guard case .candidate(let index) = row else { return }
    remove(index)
  }

  private func move(_ index: Int, by delta: Int) {
    var chain = storedChain
    guard chain.indices.contains(index), chain.indices.contains(index + delta) else { return }
    chain.swapAt(index, index + delta)
    save(chain, from: .candidate(index), selecting: .candidate(index + delta))
    host.requestRebuild(refocus: true)
  }

  private func remove(_ index: Int) {
    var chain = storedChain
    guard chain.indices.contains(index) else { return }
    chain.remove(at: index)
    save(
      chain, from: .candidate(index),
      selecting: chain.isEmpty ? .add : .candidate(min(index, chain.count - 1)))
    host.requestRebuild(refocus: true)
  }

  @discardableResult
  func save(
    _ chain: [HarnessFallbackCandidate],
    from origin: HarnessFallbackPriorityRows.RowKind,
    selecting row: HarnessFallbackPriorityRows.RowKind
  ) -> Bool {
    do {
      try context.configStore.setGlobalFallbackPriority(chain)
      writeError = nil
      pickerError = nil
      pendingListRow = row
      return true
    } catch {
      let message = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
      guard context.configStore.isAvailable else {
        leaveForBrokenDatabase(message)
        return false
      }
      switch activeSubView {
      case .list:
        writeError = message
        pendingListRow = origin
      case .picker, .efforts:
        pickerError = message
      case .note(let model):
        model.submitError = message
      }
      return false
    }
  }

  func leaveForBrokenDatabase(_ message: String) {
    activeSubView = .list
    onDatabaseBroken(message)
  }
}
