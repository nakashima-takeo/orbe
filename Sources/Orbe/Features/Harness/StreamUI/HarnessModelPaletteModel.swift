import SwiftUI

@MainActor
@Observable
final class HarnessModelPaletteModel {
  private enum PlacementMode {
    case initial
    case queryChange
    case preserve
  }

  let workspaceId: UUID
  let tabId: Int
  let target: HarnessModelPaletteTarget

  var query = "" {
    didSet {
      guard query != oldValue else { return }
      rebuild(.queryChange)
    }
  }
  private(set) var content = HarnessModelPopoverContent(sections: [], emptyMessage: nil)
  private var selection = ModalSelection<String?>(nil)
  private(set) var focusToken = 0
  private(set) var lastError: String?
  private(set) var submittingKind: HarnessAgentKind?
  private(set) var state: HarnessModelTargetState
  private var catalog: HarnessModelCatalogSnapshot
  private var quotasByKind: [HarnessAgentKind: HarnessCLIQuota]
  private var probeStatuses: [HarnessAgentKind: HarnessModelProbeStatus]
  private var policyRevision: UInt64

  var onDismiss: (() -> Void)?
  var isFront: () -> Bool = { true }
  var makeDetachedResultRoute: (() -> (HarnessModelTargetResult) -> Void)?

  @ObservationIgnored private let localization: LocalizationStore
  @ObservationIgnored private var isApplyingSync = false

  init?(
    workspaceId: UUID,
    tabId: Int,
    target: HarnessModelPaletteTarget,
    localization: LocalizationStore = LocalizationStore(language: .systemDefault)
  ) {
    guard let state = target.readState() else { return nil }
    self.workspaceId = workspaceId
    self.tabId = tabId
    self.target = target
    self.localization = localization
    self.state = state
    self.catalog = target.initialCatalog
    self.quotasByKind = target.usageStore?.quotasByKind ?? [:]
    self.probeStatuses = target.modelProbeStore?.statusByKind ?? [:]
    self.policyRevision = target.policy.revision
    rebuild(.initial)
  }

  var selectedId: String? { selection.value }
  var modality: InputModality {
    get { selection.modality }
    set { selection.modality = newValue }
  }
  var isSubmitting: Bool { submittingKind != nil }

  var statusBand: HarnessPopoverStatus? {
    if let lastError { return .failure(lastError) }
    if let submittingKind {
      let key: L10nKey =
        submittingKind == state.currentKind
        ? .harnessModelBlockerSwitching : .harnessModelPopoverHandingOff
      return .submitting(localization.string(key))
    }
    return state.modelSwitchBlocker.map { .blocked(blockerCaption($0)) }
  }

  func focus() { focusToken &+= 1 }

  func sync() {
    guard !isApplyingSync else { return }
    guard let next = target.readState() else {
      onDismiss?()
      return
    }
    let nextCatalog = target.refreshCatalog()
    let nextQuotas = target.usageStore?.quotasByKind ?? [:]
    let nextStatuses = target.modelProbeStore?.statusByKind ?? [:]
    let nextRevision = target.policy.revision
    guard
      next != state || nextCatalog != catalog || nextQuotas != quotasByKind
        || nextStatuses != probeStatuses || nextRevision != policyRevision
    else { return }
    state = next
    catalog = nextCatalog
    quotasByKind = nextQuotas
    probeStatuses = nextStatuses
    policyRevision = nextRevision
    rebuild(.preserve)
  }

  func fetchModels(for kind: HarnessAgentKind, force: Bool) {
    guard let store = target.modelProbeStore else { return }
    Task { @MainActor in
      _ = await store.fetchModelsAfterInstall(
        for: kind, condition: force ? .always : .modelsMissing)
    }
  }

  @discardableResult
  func fetchModelsFromKeyboard() -> [HarnessAgentKind] {
    guard !isSubmitting else { return [] }
    if let selectedId,
      let selectedSection = content.sections.first(where: {
        $0.rows.contains(where: { $0.id == selectedId })
      }),
      let action = selectedSection.headerFetchAction
    {
      guard !selectedSection.isFetching else { return [] }
      fetchModels(for: selectedSection.kind, force: action == .refetch)
      return [selectedSection.kind]
    }
    let uncachedSections = content.sections.filter { $0.headerFetchAction == .fetch }
    if !uncachedSections.isEmpty {
      let targets = uncachedSections.filter { !$0.isFetching }.map(\.kind)
      for kind in targets { fetchModels(for: kind, force: false) }
      return targets
    }
    guard selectedId == nil else { return [] }
    let refetchTargets =
      content.sections
      .filter { $0.headerFetchAction == .refetch && !$0.isFetching }
      .map(\.kind)
    for kind in refetchTargets { fetchModels(for: kind, force: true) }
    return refetchTargets
  }

  private var selectableIds: [String] {
    content.rows.filter { $0.isEnabled && $0.action != nil }.map(\.id)
  }

  func move(_ direction: Int) {
    let ids = selectableIds
    guard !ids.isEmpty else { return }
    guard let current = selection.value, let index = ids.firstIndex(of: current) else {
      selection.value = direction < 0 ? ids.last : ids.first
      return
    }
    selection.value = ids[(index + direction + ids.count) % ids.count]
  }

  func jump(_ direction: Int) {
    let ids = selectableIds
    guard !ids.isEmpty else { return }
    selection.value = direction < 0 ? ids.first : ids.last
  }

  func hover(_ id: String) {
    guard selectableIds.contains(id) else { return }
    selection.hoverSelect(id)
  }

  func tap(_ id: String) {
    guard selectableIds.contains(id) else { return }
    selection.value = id
    activate()
  }

  func activate() {
    guard !isSubmitting, let id = selection.value,
      let row = content.rows.first(where: { $0.id == id }), row.isEnabled,
      let action = row.action
    else { return }
    switch action {
    case .closeCurrent:
      onDismiss?()
    case .openSettings(let kind):
      onDismiss?()
      target.openAdapterSettings(kind)
    case .select(let selection):
      submit(selection)
    }
  }

  private func submit(_ selection: HarnessModelTargetSelection) {
    switch target.applySelection {
    case .sync(let apply):
      lastError = nil
      isApplyingSync = true
      let result = apply(selection)
      isApplyingSync = false
      applyExternalResult(result)
    case .async(let apply):
      submitAsync(selection, apply: apply)
    }
  }

  private func submitAsync(
    _ selection: HarnessModelTargetSelection,
    apply: @escaping (HarnessModelTargetSelection) async -> HarnessModelTargetResult
  ) {
    let detached = makeDetachedResultRoute?()
    submittingKind = selection.kind
    lastError = nil
    rebuild(.preserve)
    Task { @MainActor [weak self] in
      let result = await apply(selection)
      guard let self, self.isFront() else {
        detached?(result)
        return
      }
      self.submittingKind = nil
      self.applyExternalResult(result)
    }
  }

  func applyExternalResult(_ result: HarnessModelTargetResult) {
    switch result {
    case .switched:
      onDismiss?()
    case .rejected(let reason):
      lastError = HarnessTextSanitizer.sanitizeErrorMessage(
        reason, fallback: localization.string(.harnessModelPaletteErrorFallback))
      sync()
      rebuild(.preserve)
    }
  }

  private func rebuild(_ mode: PlacementMode) {
    let anchor = selection.value
    content = HarnessModelPopoverRows.build(
      .init(
        catalog: catalog, state: state, query: query, isDraft: target.isDraft,
        isSubmitting: isSubmitting, quotasByKind: quotasByKind, probeStatuses: probeStatuses,
        policy: target.policy.context(
          quotasByKind: quotasByKind, now: target.previewNow ?? Date())),
      localization: localization)
    let rows = content.rows
    let enabled = rows.filter { $0.isEnabled && $0.action != nil }
    let firstAuto = enabled.first(where: \.isAutoSelectable)?.id
    let restingSelection =
      enabled.first(where: \.isCurrent)?.id ?? (target.isDraft ? nil : firstAuto)
    switch mode {
    case .initial:
      selection.value = restingSelection
    case .queryChange:
      selection.value = query.isEmpty ? restingSelection : firstAuto
    case .preserve:
      let keepsAnchor = isSubmitting ? rows : enabled
      if let anchor, keepsAnchor.contains(where: { $0.id == anchor }) {
        selection.restore(anchor)
      } else {
        selection.restore(restingSelection)
      }
    }
  }

  private func blockerCaption(_ blocker: HarnessModelSwitchBlocker) -> String {
    switch blocker {
    case .closing: localization.string(.harnessModelBlockerClosing)
    case .switching: localization.string(.harnessModelBlockerSwitching)
    case .effortChanging: localization.string(.harnessModelBlockerEffortChanging)
    case .approvalPolicySwitching: localization.string(.harnessModelBlockerApprovalSwitching)
    case .notReady: localization.string(.harnessModelBlockerNotReady)
    case .turnActive: localization.string(.harnessModelBlockerTurnActive)
    }
  }
}
