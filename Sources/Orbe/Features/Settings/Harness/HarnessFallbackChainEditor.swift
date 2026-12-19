import Observation
import SwiftUI

/// 優先順 1 本（全体または役割 × グローバルまたはこの workspace）の編集。一覧の行・並べ替え・削除・上書きの
/// 作成と解除・検索ピッカーでの追加と置換を持ち、全体のフォールバック面と役割の割り当て面が共用する。
/// 書き込みは 1 操作ごとに設定 DB へ即時保存する。
@MainActor
final class HarnessFallbackChainEditor {
  enum Target: Equatable {
    case global
    case role(String)
  }

  let target: Target
  let context: HarnessSettingsContext
  private let host: SettingsSubpaletteHost
  /// 切替条件（退避しきい値・従量課金枠）を読む実効設定。
  private let conditions: () -> EffectiveSettings

  /// 保存先のスコープ。全体はパレットのスコープ、役割は面のセグメントに従う。
  var scope: SettingsScope = .global {
    didSet {
      guard scope != oldValue else { return }
      writeError = nil
      pickerMode = nil
    }
  }
  /// 開いているピッカー（nil は優先順の一覧）。
  private(set) var pickerMode: HarnessFallbackPickerRows.Mode?
  /// 直前の書き込みの失敗理由（一覧の先頭に出す）。
  private(set) var writeError: String?
  /// 書き込みで設定 DB の破損が分かったとき（呼び出し元が優先順を失敗理由の表示へ切り替える）。
  var onDatabaseBroken: (String) -> Void = { _ in }

  private var pickerKinds: [HarnessFallbackPickerRows.RowKind] = []
  private var pickerError: String?
  private var pendingListRow: HarnessFallbackPriorityRows.RowKind?
  private var pendingPickerSelection: PickerSelection?
  private var pendingClearQuery = false
  private var isObserving = false
  private var fetchTasks: [HarnessAgentKind: Task<Void, Never>] = [:]

  private enum PickerSelection {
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

  private var storeScope: HarnessFallbackScope {
    scope == .global ? .global : .workspace(context.workspaceId)
  }

  /// この保存先に保存された優先順。workspace スコープで未上書きなら nil。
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

  /// 利用枠・温存・優先順・切替条件・モデル候補取得の変化で面を組み直す。`stop()` まで続く。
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

  /// 優先順の一覧の行（呼び出し元が自分の見出しの後ろへ並べる）。
  func buildList(config: HarnessConfigSnapshot) -> HarnessFallbackPriorityRows.BuildResult {
    let l10n = host.localization
    let catalog = context.modelCatalog(settings: host.effectiveWorkspaceSettings)
    let statuses = Dictionary(
      uniqueKeysWithValues: catalog.entries.map { ($0.kind, $0.adapterStatus) })
    let policy = context.fallbackPolicy(conditions: conditions(), adapterStatuses: statuses)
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

  /// 次の描画で選ぶ一覧の行（1 回だけ返す）。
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

  /// `⌥↑` / `⌥↓`。候補行でだけ消費する。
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

  /// 現在のグローバル側の優先順をコピーして、この workspace の上書きを作る。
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
  private func save(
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

  /// 書き込み 1 回。成功なら `row`、失敗なら操作した `origin` を次の描画で選ぶ。再描画は呼び出し側が行う。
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

extension HarnessFallbackChainEditor {
  private func openPicker(_ mode: HarnessFallbackPickerRows.Mode) {
    writeError = nil
    pickerError = nil
    pickerMode = mode
    pendingClearQuery = true
    pendingPickerSelection = .initial
    host.requestRebuild(refocus: true)
  }

  /// ピッカーを閉じて一覧へ戻る（`Esc`・現在値の確定）。
  func closePicker() {
    guard let mode = pickerMode else { return }
    pickerMode = nil
    pickerError = nil
    pendingClearQuery = true
    switch mode {
    case .add: pendingListRow = .add
    case .replace(let index): pendingListRow = .candidate(index)
    }
    host.requestRebuild(refocus: true)
  }

  /// ピッカーの開閉で検索欄を空にする要求を消化する。一覧とピッカーのどちらの描画でも最初に呼ぶ。
  func applyPendingQueryClear(to palette: PaletteModel) {
    guard pendingClearQuery else { return }
    pendingClearQuery = false
    palette.query = ""
  }

  func renderPicker(into palette: PaletteModel) -> Int? {
    let l10n = host.localization
    applyPendingQueryClear(to: palette)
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
      _ = await probeStore.fetchModels(
        for: kind, customAdapterCommand: .some(command), force: false)
      guard let self else { return }
      self.fetchTasks[kind] = nil
      if self.isObserving { self.host.requestRebuild(refocus: false) }
    }
  }
}
