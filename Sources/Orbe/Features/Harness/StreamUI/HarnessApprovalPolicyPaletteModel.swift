import SwiftUI

/// カード直結の承認ポリシーポップオーバー（固定 3 行）。`HarnessApprovalPolicyPaletteTarget` へ確定する。
@MainActor
@Observable
final class HarnessApprovalPolicyPaletteModel {
  let workspaceId: UUID
  let tabId: Int
  let target: HarnessApprovalPolicyPaletteTarget

  private(set) var state: HarnessApprovalPolicyTargetState
  private var selection = ModalSelection<HarnessApprovalPolicy?>(nil)
  private(set) var focusToken = 0
  private(set) var lastError: String?
  private(set) var isSubmitting = false

  var onDismiss: (() -> Void)?

  @ObservationIgnored private let localization: LocalizationStore
  /// 同期の適用中か（適用が起こす投影の更新から `sync()` へ再入させない）。
  @ObservationIgnored private var isApplyingSync = false

  /// 対象が既に消えている（`readState() == nil`）ときは `nil`。
  init?(
    workspaceId: UUID,
    tabId: Int,
    target: HarnessApprovalPolicyPaletteTarget,
    localization: LocalizationStore = LocalizationStore(language: .systemDefault)
  ) {
    guard let state = target.readState() else { return nil }
    self.workspaceId = workspaceId
    self.tabId = tabId
    self.target = target
    self.localization = localization
    self.state = state
    selection.value = isEnabled ? state.currentPolicy : nil
  }

  var selectedPolicy: HarnessApprovalPolicy? { selection.value }
  var modality: InputModality {
    get { selection.modality }
    set { selection.modality = newValue }
  }
  var isEnabled: Bool { !isSubmitting && state.blocker == nil }

  var statusBand: HarnessPopoverStatus? {
    if let lastError { return .failure(lastError) }
    if isSubmitting { return .submitting(localization.string(.harnessApprovalBlockerSwitching)) }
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
    state = next
    reconcileSelection()
  }

  func move(_ direction: Int) {
    guard isEnabled else { return }
    let all = HarnessApprovalPolicy.allCases
    let index = selection.value.flatMap { all.firstIndex(of: $0) } ?? (direction < 0 ? 0 : -1)
    selection.value = all[(index + direction + all.count) % all.count]
  }

  func jump(_ direction: Int) {
    guard isEnabled else { return }
    selection.value = direction < 0 ? HarnessApprovalPolicy.allCases.first : .allCases.last
  }

  func hover(_ policy: HarnessApprovalPolicy) {
    guard isEnabled else { return }
    selection.hoverSelect(policy)
  }

  func tap(_ policy: HarnessApprovalPolicy) {
    guard isEnabled else { return }
    selection.value = policy
    activate()
  }

  func activate() {
    guard isEnabled, let policy = selection.value else { return }
    guard policy != state.currentPolicy else {
      onDismiss?()
      return
    }
    lastError = nil
    switch target.applyPolicy {
    case .sync(let apply):
      isApplyingSync = true
      let result = apply(policy)
      isApplyingSync = false
      applyResult(result)
    case .async(let apply):
      isSubmitting = true
      Task { @MainActor [weak self] in
        let result = await apply(policy)
        guard let self else { return }
        self.isSubmitting = false
        self.applyResult(result)
      }
    }
  }

  private func applyResult(_ result: HarnessSetApprovalPolicyResult) {
    switch result {
    case .switched:
      onDismiss?()
    case .rejected(let reason):
      lastError = HarnessTextSanitizer.sanitizeErrorMessage(
        reason, fallback: localization.string(.harnessApprovalPaletteErrorFallback))
      sync()
      reconcileSelection()
    }
  }

  private func reconcileSelection() {
    if !isEnabled {
      selection.restore(nil)
    } else if selection.value == nil {
      selection.restore(state.currentPolicy)
    }
  }

  private func blockerCaption(_ blocker: HarnessApprovalPolicySwitchBlocker) -> String {
    switch blocker {
    case .closing: localization.string(.harnessApprovalBlockerClosing)
    case .switching: localization.string(.harnessApprovalBlockerSwitching)
    case .modelSwitching: localization.string(.harnessApprovalBlockerModelSwitching)
    case .notReady: localization.string(.harnessApprovalBlockerNotReady)
    }
  }
}
