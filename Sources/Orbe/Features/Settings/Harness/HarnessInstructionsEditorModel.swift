import Foundation

/// ローカル指示（リポジトリ共通・workspace 固有・グローバル）の 3 層編集とデバウンス自動保存モデル。
@MainActor
@Observable
final class HarnessInstructionsEditorModel {
  static let debounceDelay: TimeInterval = 0.3

  enum Layer: Int, CaseIterable {
    case repository
    case workspace
    case global

    var tabKey: String {
      switch self {
      case .repository: "repository"
      case .workspace: "workspace"
      case .global: "global"
      }
    }

    var labelKey: L10nKey {
      switch self {
      case .repository: .settingsHarnessInstructionsLayerRepo
      case .workspace: .settingsHarnessInstructionsLayerWs
      case .global: .settingsHarnessInstructionsLayerGlobal
      }
    }
  }

  enum Feedback: Equatable {
    case saved
    case deleted
  }

  enum ValidationError: Equatable {
    case tooLarge(actualBytes: Int)
    case containsNul
  }

  private struct LayerState {
    var draft: String = ""
    var saved: String?
    var validationError: ValidationError?
    var saveError: String?
  }

  let context: HarnessSettingsContext
  let localization: LocalizationStore

  private(set) var activeLayer: Layer
  private(set) var isConfigAvailable: Bool
  private var states: [Layer: LayerState] = [:]
  private(set) var feedback: Feedback?
  var isFieldFocused = false
  private(set) var syncRevision = 0

  @ObservationIgnored nonisolated(unsafe) private var cancelDebounce: (() -> Void)?
  @ObservationIgnored private var pendingDebounceLayer: Layer?

  @ObservationIgnored var onChromeSync: () -> Void = {}
  @ObservationIgnored var onRebuildNeeded: (_ refocus: Bool) -> Void = { _ in }
  @ObservationIgnored var onFocusRequested: () -> Void = {}
  @ObservationIgnored var onEscape: () -> Void = {}

  init(context: HarnessSettingsContext, localization: LocalizationStore) {
    self.context = context
    self.localization = localization
    self.activeLayer = context.repositoryTarget?.gitCommonDir != nil ? .repository : .workspace
    self.isConfigAvailable = context.configStore.isAvailable
    loadInitialValues()
  }

  deinit {
    cancelDebounce?()
  }

  var canEditActiveLayer: Bool { canEdit(activeLayer) }

  var currentDraft: String {
    get { state(for: activeLayer).draft }
    set { updateDraft(newValue) }
  }

  var activeValidationError: ValidationError? { state(for: activeLayer).validationError }

  var saveError: String? { state(for: activeLayer).saveError }

  func saveError(for layer: Layer) -> String? { state(for: layer).saveError }

  var activeByteCount: Int { currentDraft.utf8.count }

  /// 上限（1 MiB）の 80% 以上または超過時にバイト数表示を出す。
  var showsByteCount: Bool {
    activeByteCount * 5 >= HarnessInstructionText.maxBytes * 4
  }

  var canClear: Bool {
    let layerState = state(for: activeLayer)
    return canEditActiveLayer && (layerState.saved != nil || !layerState.draft.isEmpty)
  }

  func canEdit(_ layer: Layer) -> Bool {
    guard isConfigAvailable else { return false }
    if layer == .repository {
      return context.repositoryTarget?.gitCommonDir != nil
    }
    return true
  }

  func isDirty(for layer: Layer) -> Bool {
    guard canEdit(layer) else { return false }
    let layerState = state(for: layer)
    if layerState.validationError != nil { return true }
    return hasUnsavedChange(in: layerState)
  }

  func indicator(for layer: Layer) -> PaletteModel.SegmentIndicator {
    guard canEdit(layer) else { return .none }
    if isDirty(for: layer) { return .dirty }
    return state(for: layer).saved != nil ? .saved : .none
  }

  func selectLayer(_ layer: Layer) {
    guard layer != activeLayer else { return }
    cancelPendingDebounce()
    flushLayer(activeLayer, notifyUI: false)
    syncConfigAvailability(notifyIfDegraded: false)
    activeLayer = layer
    feedback = nil
    onRebuildNeeded(true)
  }

  func cycleLayer(forward: Bool) {
    let all = Layer.allCases
    guard let current = all.firstIndex(of: activeLayer) else { return }
    let next = (current + (forward ? 1 : all.count - 1)) % all.count
    selectLayer(all[next])
  }

  func clearActiveLayer() {
    syncConfigAvailability(notifyIfDegraded: true)
    guard canClear, let scope = instructionScope(for: activeLayer) else { return }
    cancelPendingDebounce()
    let layer = activeLayer
    guard state(for: layer).saved != nil else {
      states[layer] = LayerState()
      feedback = nil
      syncRevision &+= 1
      onChromeSync()
      onFocusRequested()
      return
    }
    let wasAvailable = isConfigAvailable
    do {
      try context.configStore.setInstruction("", scope: scope)
      states[layer] = LayerState()
      feedback = .deleted
      syncRevision &+= 1
      onChromeSync()
      onFocusRequested()
    } catch {
      handleWriteFailure(error, for: layer, wasAvailable: wasAvailable, notifyUI: true)
    }
  }

  /// 離脱・別オーバーレイ差し替え・アプリ終了時の同期フラッシュ（全層対象・冪等）。
  func flushForLeave() {
    cancelPendingDebounce()
    syncConfigAvailability(notifyIfDegraded: false)
    for layer in Layer.allCases {
      flushLayer(layer, notifyUI: false)
    }
  }

  private func state(for layer: Layer) -> LayerState {
    states[layer] ?? LayerState()
  }

  private func normalizedForStorage(_ text: String) -> String? {
    HarnessInstructionText.trimUnicodeWhitespace(text).isEmpty ? nil : text
  }

  private func hasUnsavedChange(in layerState: LayerState) -> Bool {
    normalizedForStorage(layerState.draft) != layerState.saved
  }

  private func loadInitialValues() {
    for layer in Layer.allCases {
      let value = instructionScope(for: layer).flatMap {
        context.configStore.instruction(scope: $0)
      }
      states[layer] = LayerState(draft: value ?? "", saved: value)
    }
  }

  private func instructionScope(for layer: Layer) -> HarnessInstructionScope? {
    switch layer {
    case .repository:
      context.repositoryTarget?.gitCommonDir.map(HarnessInstructionScope.repository)
    case .workspace:
      .workspace(context.workspaceId)
    case .global:
      .global
    }
  }

  private func updateDraft(_ newValue: String) {
    syncConfigAvailability(notifyIfDegraded: true)
    guard canEditActiveLayer else { return }
    let layer = activeLayer
    var layerState = state(for: layer)
    layerState.draft = newValue
    layerState.saveError = nil
    feedback = nil

    if let error = validate(newValue) {
      cancelPendingDebounce()
      layerState.validationError = error
      states[layer] = layerState
      onChromeSync()
      return
    }
    layerState.validationError = nil
    states[layer] = layerState

    guard hasUnsavedChange(in: layerState) else {
      cancelPendingDebounce()
      onChromeSync()
      return
    }

    cancelPendingDebounce()
    pendingDebounceLayer = layer
    cancelDebounce = context.scheduleDebounce(Self.debounceDelay) { [weak self] in
      self?.performDebouncedFlush(for: layer)
    }
    onChromeSync()
  }

  private func validate(_ text: String) -> ValidationError? {
    let utf8Count = text.utf8.count
    if utf8Count > HarnessInstructionText.maxBytes {
      return .tooLarge(actualBytes: utf8Count)
    }
    if text.utf8.contains(0x00) {
      return .containsNul
    }
    return nil
  }

  private func performDebouncedFlush(for layer: Layer) {
    guard pendingDebounceLayer == layer else { return }
    cancelDebounce = nil
    pendingDebounceLayer = nil
    flushLayer(layer, notifyUI: true)
  }

  private func flushLayer(_ layer: Layer, notifyUI: Bool) {
    let layerState = state(for: layer)
    guard canEdit(layer),
      layerState.validationError == nil,
      hasUnsavedChange(in: layerState),
      let scope = instructionScope(for: layer)
    else { return }

    let normalized = normalizedForStorage(layerState.draft)
    let wasAvailable = isConfigAvailable
    do {
      try context.configStore.setInstruction(layerState.draft, scope: scope)
      states[layer, default: LayerState()].saved = normalized
      states[layer, default: LayerState()].saveError = nil
      if layer == activeLayer {
        feedback = normalized == nil ? .deleted : .saved
      }
      if notifyUI {
        onChromeSync()
      }
    } catch {
      handleWriteFailure(error, for: layer, wasAvailable: wasAvailable, notifyUI: notifyUI)
    }
  }

  private func handleWriteFailure(
    _ error: Error, for layer: Layer, wasAvailable: Bool, notifyUI: Bool
  ) {
    states[layer, default: LayerState()].saveError =
      HarnessSettingsContext.sanitizedStoreError(error, l10n: localization)
    if layer == activeLayer {
      feedback = nil
    }
    isConfigAvailable = context.configStore.isAvailable
    guard notifyUI else { return }
    if wasAvailable && !isConfigAvailable {
      cancelPendingDebounce()
      onRebuildNeeded(true)
    } else {
      onChromeSync()
    }
  }

  @discardableResult
  private func syncConfigAvailability(notifyIfDegraded: Bool) -> Bool {
    let nowAvailable = context.configStore.isAvailable
    let degraded = isConfigAvailable && !nowAvailable
    if isConfigAvailable != nowAvailable {
      isConfigAvailable = nowAvailable
    }
    if degraded && notifyIfDegraded {
      cancelPendingDebounce()
      onRebuildNeeded(true)
    }
    return nowAvailable
  }

  private func cancelPendingDebounce() {
    cancelDebounce?()
    cancelDebounce = nil
    pendingDebounceLayer = nil
  }
}
