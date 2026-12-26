import Observation
import SwiftUI

@MainActor
final class HarnessFallbackChainEditor {
  enum Target: Equatable {
    case global
    case role(String)
  }

  let target: Target
  let context: HarnessSettingsContext
  let host: SettingsSubpaletteHost
  let conditions: () -> EffectiveSettings

  var scope: SettingsScope = .global {
    didSet {
      guard scope != oldValue else { return }
      writeError = nil
      pickerMode = nil
    }
  }
  var pickerMode: HarnessFallbackPickerRows.Mode?
  var writeError: String?
  var onDatabaseBroken: (String) -> Void = { _ in }

  var pickerKinds: [HarnessFallbackPickerRows.RowKind] = []
  var pickerError: String?
  var pendingListRow: HarnessFallbackPriorityRows.RowKind?
  var pendingPickerSelection: PickerSelection?
  var pendingClearQuery = false
  private(set) var isObserving = false
  var fetchTasks: [HarnessAgentKind: Task<Void, Never>] = [:]

  enum PickerSelection {
    case initial
    case firstEnabled
  }

  init(
    target: Target,
    context: HarnessSettingsContext,
    host: SettingsSubpaletteHost,
    conditions: @escaping () -> EffectiveSettings
  ) {
    self.target = target
    self.context = context
    self.host = host
    self.conditions = conditions
  }

  var storeScope: HarnessFallbackScope {
    scope == .global ? .global : .workspace(context.workspaceId)
  }

  func storedChain(in config: HarnessConfigSnapshot) -> [HarnessFallbackCandidate]? {
    let fallback = config.fallback
    switch (target, scope) {
    case (.global, .global): return fallback.globalChain
    case (.global, .workspace): return fallback.workspaceChains[context.workspaceId]
    case (.role(let name), .global): return fallback.globalRoleChains[name] ?? []
    case (.role(let name), .workspace):
      return fallback.workspaceRoleChains[context.workspaceId]?[name]
    }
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

  func buildList(config: HarnessConfigSnapshot) -> HarnessFallbackPriorityRows.BuildResult {
    let l10n = host.localization
    let catalog = context.modelCatalog(settings: host.effectiveWorkspaceSettings)
    let statuses = Dictionary(
      uniqueKeysWithValues: catalog.entries.map { ($0.kind, $0.adapterStatus) })
    let policy = context.fallbackPolicy(
      conditions: conditions(), adapterStatuses: statuses, catalog: catalog)
    let resolvedGlobal = config.resolveGlobalFallbackPriority(workspaceId: context.workspaceId)
    let inheritedSummary: String
    let emptyLabel: String
    let emptySummary: String?
    switch target {
    case .global:
      inheritedSummary = HarnessFallbackPriorityRows.summary(resolvedGlobal.globalChain, l10n: l10n)
      emptyLabel = l10n.string(.settingsHarnessFallbackUnset)
      emptySummary = nil
    case .role(let name):
      let globalRole = config.fallback.globalRoleChains[name] ?? []
      inheritedSummary =
        globalRole.isEmpty
        ? l10n.string(.settingsHarnessRoleInheritChain)
        : HarnessFallbackPriorityRows.summary(globalRole, l10n: l10n)
      emptyLabel = l10n.string(.settingsHarnessFallbackInheritGlobal)
      emptySummary = HarnessFallbackPriorityRows.summary(resolvedGlobal.effective, l10n: l10n)
    }
    return HarnessFallbackPriorityRows.build(
      HarnessFallbackPriorityRows.Input(
        chain: storedChain(in: config),
        isWorkspaceScope: scope == .workspace,
        inheritedSummary: inheritedSummary,
        emptyLabel: emptyLabel,
        emptySummary: emptySummary,
        policy: policy,
        l10n: l10n,
        onMove: { [weak self] index, delta in self?.move(index, by: delta) },
        onRemove: { [weak self] index in self?.remove(index) }))
  }

  func takePendingListRow() -> HarnessFallbackPriorityRows.RowKind? {
    defer { pendingListRow = nil }
    return pendingListRow
  }

  func activate(_ row: HarnessFallbackPriorityRows.RowKind) {
    switch row {
    case .candidate(let index): openPicker(.replace(index))
    case .add: openPicker(.add)
    case .createOverride: createOverride()
    case .clearOverride: clearOverride()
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
    guard var chain = storedChain(in: context.configStore.snapshot()),
      chain.indices.contains(index), chain.indices.contains(index + delta)
    else { return }
    chain.swapAt(index, index + delta)
    save(chain, scope: storeScope, from: .candidate(index), selecting: .candidate(index + delta))
    host.requestRebuild(refocus: true)
  }

  private func remove(_ index: Int) {
    guard var chain = storedChain(in: context.configStore.snapshot()),
      chain.indices.contains(index)
    else { return }
    chain.remove(at: index)
    save(
      chain, scope: storeScope, from: .candidate(index),
      selecting: chain.isEmpty ? .add : .candidate(min(index, chain.count - 1)))
    host.requestRebuild(refocus: true)
  }

  private func createOverride() {
    let fallback = context.configStore.snapshot().fallback
    let base: [HarnessFallbackCandidate]
    switch target {
    case .global: base = fallback.globalChain
    case .role(let name): base = fallback.globalRoleChains[name] ?? []
    }
    save(
      base, scope: .workspace(context.workspaceId), from: .createOverride,
      selecting: base.isEmpty ? .add : .candidate(0))
    host.requestRebuild(refocus: true)
  }

  private func clearOverride() {
    let store = context.configStore
    perform(from: .clearOverride, selecting: .createOverride) {
      switch target {
      case .global:
        try store.removeWorkspaceGlobalFallbackPriorityOverride(workspaceId: context.workspaceId)
      case .role(let name):
        try store.removeRoleFallbackPriority(
          for: name, scope: .workspace(context.workspaceId))
      }
    }
    host.requestRebuild(refocus: true)
  }

  @discardableResult
  func save(
    _ chain: [HarnessFallbackCandidate],
    scope: HarnessFallbackScope,
    from origin: HarnessFallbackPriorityRows.RowKind,
    selecting row: HarnessFallbackPriorityRows.RowKind
  ) -> Bool {
    let store = context.configStore
    return perform(from: origin, selecting: row) {
      switch target {
      case .global: try store.setGlobalFallbackPriority(chain, scope: scope)
      case .role(let name): try store.setRoleFallbackPriority(chain, for: name, scope: scope)
      }
    }
  }

  @discardableResult
  private func perform(
    from origin: HarnessFallbackPriorityRows.RowKind,
    selecting row: HarnessFallbackPriorityRows.RowKind,
    _ write: () throws -> Void
  ) -> Bool {
    do {
      try write()
      writeError = nil
      pickerError = nil
      pendingListRow = row
      return true
    } catch {
      let message = HarnessSettingsContext.sanitizedStoreError(error, l10n: host.localization)
      if !context.configStore.isAvailable {
        pickerMode = nil
        onDatabaseBroken(message)
      } else if pickerMode != nil {
        pickerError = message
      } else {
        writeError = message
        pendingListRow = origin
      }
      return false
    }
  }
}
