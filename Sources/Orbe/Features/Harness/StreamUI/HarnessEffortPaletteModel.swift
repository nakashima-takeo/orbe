import SwiftUI

@MainActor
@Observable
final class HarnessEffortPaletteModel {
  let workspaceId: UUID
  let tabId: Int
  let target: HarnessEffortPaletteTarget

  private(set) var state: HarnessEffortTargetState
  var selection = HarnessEffortListSelection(nil)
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
    loader = makeLoader()
    reconcileSelection()
  }

  var content: HarnessEffortListContent {
    let saved = target.efforts.configStore.defaultEffort(kind: state.kind, model: state.model)
    return .conversation(
      state: state, defaultValue: saved ?? loader?.cliSetting,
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
    guard !isApplyingSync else { return }
    guard let next = target.readState() else {
      onDismiss?()
      return
    }
    guard next != state else { return }
    let isSameModel = next.kind == state.kind && next.model == state.model
    let previous = state.current
    if next.blocker?.isChangingConfig == true, isSameModel {
      state.blocker = next.blocker
    } else {
      state = next
    }
    if isSameModel {
      selection.follow(from: previous, to: state.current)
    } else {
      selection.restore(nil)
      loader = makeLoader()
    }
    reconcileSelection()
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
        if case .rejected = result { self.selection.restore(value) }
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
      reconcileSelection()
    }
  }

  private func makeLoader() -> HarnessEffortLoader {
    HarnessEffortLoader(
      kind: state.kind, model: state.model, source: target.efforts,
      needsCandidates: target.efforts.catalog.candidates(
        for: state.kind, model: state.model)?.isFetched != true,
      needsCLISetting: target.efforts.configStore.defaultEffort(
        kind: state.kind, model: state.model) == nil,
      localization: localization, onFetched: { [weak self] in self?.sync() })
  }

  private func reconcileSelection() {
    if !isEnabled {
      selection.restore(nil)
    } else if selection.id == nil {
      selection.restore(state.current)
    }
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
