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

  let context: HarnessSettingsContext
  let localization: LocalizationStore

  private(set) var activeLayer: Layer
  private var drafts: [Layer: String] = [:]
  private var savedValues: [Layer: String] = [:]
  private var flushedDrafts: [Layer: String] = [:]
  private(set) var validationErrors: [Layer: ValidationError] = [:]
  private(set) var saveError: String?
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
    loadInitialValues()
  }

  deinit {
    cancelDebounce?()
  }

  var isConfigAvailable: Bool { context.configStore.isAvailable }

  var canEditActiveLayer: Bool { canEdit(activeLayer) }

  var currentDraft: String {
    get { drafts[activeLayer] ?? "" }
    set { updateDraft(newValue) }
  }

  var activeValidationError: ValidationError? { validationErrors[activeLayer] }

  var activeByteCount: Int { currentDraft.utf8.count }

  /// 上限（1 MiB）の 80% 以上または超過時にバイト数表示を出す。
  var showsByteCount: Bool {
    activeByteCount * 5 >= HarnessInstructionText.maxBytes * 4
  }

  var canClear: Bool {
    canEditActiveLayer && (savedValues[activeLayer] != nil || !currentDraft.isEmpty)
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
    if validationErrors[layer] != nil { return true }
    return (drafts[layer] ?? "") != (flushedDrafts[layer] ?? "")
  }

  func indicator(for layer: Layer) -> PaletteModel.SegmentIndicator {
    guard canEdit(layer) else { return .none }
    if isDirty(for: layer) { return .dirty }
    return savedValues[layer] != nil ? .saved : .none
  }

  func selectLayer(_ layer: Layer) {
    guard layer != activeLayer else { return }
    flushLayer(activeLayer, notifyUI: false)
    cancelPendingDebounce()
    activeLayer = layer
    saveError = nil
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
    guard canClear, let scope = instructionScope(for: activeLayer) else { return }
    cancelPendingDebounce()
    let wasAvailable = isConfigAvailable
    do {
      try context.configStore.setInstruction("", scope: scope)
      drafts[activeLayer] = ""
      savedValues[activeLayer] = nil
      flushedDrafts[activeLayer] = ""
      validationErrors[activeLayer] = nil
      saveError = nil
      feedback = .deleted
      syncRevision &+= 1
      onChromeSync()
      onFocusRequested()
    } catch {
      handleWriteFailure(error, wasAvailable: wasAvailable, notifyUI: true)
    }
  }

  /// 離脱・別オーバーレイ差し替え・アプリ終了時の同期フラッシュ（冪等）。
  func flushForLeave() {
    cancelPendingDebounce()
    flushLayer(activeLayer, notifyUI: false)
  }

  private func loadInitialValues() {
    for layer in Layer.allCases {
      let value = instructionScope(for: layer).flatMap {
        context.configStore.instruction(scope: $0)
      }
      if let value {
        savedValues[layer] = value
      }
      drafts[layer] = value ?? ""
      flushedDrafts[layer] = value ?? ""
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
    guard canEditActiveLayer else { return }
    let layer = activeLayer
    drafts[layer] = newValue
    saveError = nil
    feedback = nil

    if let error = validate(newValue) {
      cancelPendingDebounce()
      validationErrors[layer] = error
      onChromeSync()
      return
    }
    validationErrors[layer] = nil

    guard newValue != (flushedDrafts[layer] ?? "") else {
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
    guard canEdit(layer),
      validationErrors[layer] == nil,
      let scope = instructionScope(for: layer)
    else { return }
    let draft = drafts[layer] ?? ""
    guard draft != (flushedDrafts[layer] ?? "") else { return }

    let wasAvailable = isConfigAvailable
    do {
      try context.configStore.setInstruction(draft, scope: scope)
      let deleted = HarnessInstructionText.trimUnicodeWhitespace(draft).isEmpty
      savedValues[layer] = deleted ? nil : draft
      flushedDrafts[layer] = draft
      saveError = nil
      if layer == activeLayer {
        feedback = deleted ? .deleted : .saved
      }
      if notifyUI {
        onChromeSync()
      }
    } catch {
      handleWriteFailure(error, wasAvailable: wasAvailable, notifyUI: notifyUI)
    }
  }

  private func handleWriteFailure(_ error: Error, wasAvailable: Bool, notifyUI: Bool) {
    saveError = HarnessSettingsContext.sanitizedStoreError(error, l10n: localization)
    feedback = nil
    guard notifyUI else { return }
    if wasAvailable && !isConfigAvailable {
      onRebuildNeeded(true)
    } else {
      onChromeSync()
    }
  }

  private func cancelPendingDebounce() {
    cancelDebounce?()
    cancelDebounce = nil
    pendingDebounceLayer = nil
  }
}
