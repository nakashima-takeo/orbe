import SwiftUI

@MainActor
@Observable
final class HarnessEffortPaletteModel {
  let workspaceId: UUID
  let tabId: Int
  let target: HarnessEffortPaletteTarget

  private(set) var state: HarnessEffortTargetState
  var selection: HarnessEffortListSelection
  private(set) var focusToken = 0
  private(set) var lastError: String?
  private(set) var isSubmitting = false
  private var loader: HarnessEffortLoader?

  var onDismiss: (() -> Void)?

  @ObservationIgnored private let localization: LocalizationStore
  @ObservationIgnored private var isApplyingSync = false

  init?(
    workspaceId: UUID,
    tabId: Int,
    target: HarnessEffortPaletteTarget,
    localization: LocalizationStore = LocalizationStore(language: .systemDefault)
  ) {
    guard let state = target.readState() else { return nil }
    self.workspaceId = workspaceId
    self.tabId = tabId
    self.target = target
    self.localization = localization
    self.state = state
    selection = HarnessEffortListSelection(state.current)
    loader = makeLoader()
  }

  var content: HarnessEffortListContent {
    let saved = target.efforts.configStore.defaultEffort(kind: state.kind, model: state.model)
    return .conversation(
      state: state,
      defaultValue: saved ?? (state.isConnectedAgy ? state.openingEffort : loader?.cliSetting),
      fetch: loader?.fetch ?? .finished, localization: localization)
  }

  var preferredWidth: CGFloat {
    state.options?.contains { $0.detail != nil } == true
      ? Theme.Layout.harnessPopoverEffortDetailWidth : Theme.Layout.harnessPopoverEffortWidth
  }

  var isEnabled: Bool { !isSubmitting && state.blocker == nil }

  var statusBand: HarnessPopoverStatus? {
    if let lastError { return .failure(lastError) }
    if isSubmitting { return .submitting(localization.string(.harnessEffortBlockerChanging)) }
    return state.blocker.map { .blocked(blockerCaption($0)) }
  }

  func focus() { focusToken &+= 1 }

  func sync() {
    sync(fetched: nil, source: nil)
  }

  private func sync(fetched: HarnessEffortCandidates?, source: HarnessProbeSource?) {
    guard !isApplyingSync else { return }
    guard var next = target.readState() else {
      onDismiss?()
      return
    }
    let isResolvedCurrentLoader =
      next.kind == state.kind && next.model == state.model
      && (next.draftSource.flatMap { draft in
        source.map { draft.hasSameTargetAndConfiguration(as: $0) }
      } ?? false)
    let isSameModel =
      (next.kind == state.kind && next.model == state.model
        && next.draftSource == state.draftSource)
      || isResolvedCurrentLoader
    if let draft = next.draftSource, next.options == nil {
      if isSameModel, let source, draft.hasSameTargetAndConfiguration(as: source), let fetched {
        next.options = fetched.options
        next.recommended = fetched.recommended
      } else if isSameModel {
        next.options = state.options
        next.recommended = state.recommended
      }
    }
    guard next != state else { return }
    let previous = state.current
    if next.blocker?.isChangingConfig == true, isSameModel {
      state.blocker = next.blocker
    } else {
      state = next
    }
    guard isSameModel else {
      selection.restore(state.current)
      loader = makeLoader()
      return
    }
    selection.follow(from: previous, to: state.current)
    if selection.id.flatMap({ state.options?.option($0) }) == nil {
      selection.restore(state.current)
    }
  }

  func move(_ direction: Int) {
    guard isEnabled else { return }
    selection.move(direction, in: content.rows)
  }

  func jump(_ direction: Int) {
    guard isEnabled else { return }
    selection.jump(direction, in: content.rows)
  }

  func hover(_ id: String) {
    guard isEnabled else { return }
    selection.hover(id)
  }

  func tap(_ id: String) {
    guard isEnabled else { return }
    selection.select(id)
    activate()
  }

  func activate() {
    guard isEnabled, let value = content.rows.first(where: { $0.id == selection.id })?.value
    else { return }
    lastError = nil
    switch target.applyEffort {
    case .sync(let apply):
      isApplyingSync = true
      let result = apply(value)
      isApplyingSync = false
      applyResult(result)
    case .async(let apply):
      isSubmitting = true
      Task { @MainActor [weak self] in
        let result = await apply(value)
        guard let self else { return }
        self.isSubmitting = false
        self.applyResult(result)
      }
    }
  }

  private func applyResult(_ result: HarnessSetEffortResult) {
    switch result {
    case .changed:
      onDismiss?()
    case .rejected(let reason):
      lastError = HarnessTextSanitizer.sanitizeErrorMessage(
        reason, fallback: localization.string(.harnessEffortErrorFallback))
      sync()
    }
  }

  private func makeLoader() -> HarnessEffortLoader? {
    guard !state.isConnectedAgy else { return nil }
    let loader = HarnessEffortLoader(
      kind: state.kind, model: state.model, source: target.efforts,
      needsCLISetting: target.efforts.configStore.defaultEffort(
        kind: state.kind, model: state.model) == nil,
      localization: localization)
    let model = state.model
    loader.onFetched = { [weak self] source, candidates in
      guard self?.state.model == model else { return }
      self?.sync(fetched: candidates, source: source)
    }
    return loader
  }

  private func blockerCaption(_ blocker: HarnessEffortChangeBlocker) -> String {
    switch blocker {
    case .closing: localization.string(.harnessEffortBlockerClosing)
    case .notReady: localization.string(.harnessEffortBlockerNotReady)
    case .modelSwitching: localization.string(.harnessEffortBlockerModelSwitching)
    case .approvalPolicySwitching: localization.string(.harnessEffortBlockerApprovalSwitching)
    case .effortChanging: localization.string(.harnessEffortBlockerChanging)
    }
  }
}
