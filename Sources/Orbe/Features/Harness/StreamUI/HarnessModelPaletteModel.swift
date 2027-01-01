import SwiftUI

@MainActor
@Observable
final class HarnessModelPaletteModel {
  private enum PlacementMode {
    case initial
    case queryChange
    case preserve
  }

  private enum Submission: Equatable {
    case model(HarnessAgentKind)
    case effort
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
  var selection = ModalSelection<String?>(nil)
  private(set) var focusToken = 0
  private(set) var lastError: String?
  private var submission: Submission?
  private(set) var state: HarnessModelTargetState
  private var catalog: HarnessModelCatalogSnapshot
  private var quotasByKind: [HarnessAgentKind: HarnessCLIQuota]
  private var probeStatuses: [HarnessAgentKind: HarnessModelProbeStatus]
  private var policyRevision: UInt64
  var effortEditor: HarnessDefaultEffortEditor?
  var effortSelection = HarnessEffortListSelection(nil)

  var onDismiss: (() -> Void)?
  var isFront: () -> Bool = { true }
  var makeDetachedResultRoute: (() -> (HarnessModelTargetResult) -> Void)?

  @ObservationIgnored let localization: LocalizationStore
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
    self.quotasByKind = target.launchQuotas
    self.probeStatuses = target.probeStatuses
    self.policyRevision = target.policy.revision
    rebuild(.initial)
  }

  var selectedId: String? { selection.value }
  var modality: InputModality {
    get { selection.modality }
    set { selection.modality = newValue }
  }
  var isSubmitting: Bool { submission != nil }

  var statusBand: HarnessPopoverStatus? {
    if let lastError { return .failure(lastError) }
    if let submission {
      let key: L10nKey =
        switch submission {
        case .effort: .harnessModelBlockerEffortChanging
        case .model(let kind) where kind == state.currentKind: .harnessModelBlockerSwitching
        case .model: .harnessModelPopoverHandingOff
        }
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
    let nextQuotas = target.launchQuotas
    let nextStatuses = target.probeStatuses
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
    let source = target.efforts?.target(for: kind)
    let command: String?? = source.map { $0.customAdapterCommand }
    Task { @MainActor [workspaceId] in
      _ = await store.fetchModelsAfterInstall(
        for: kind, customAdapterCommand: command, workspaceId: workspaceId, cwd: source?.cwd,
        condition: force ? .always : .modelsMissing)
    }
  }

  @discardableResult
  func fetchModelsFromKeyboard() -> [HarnessAgentKind] {
    guard !isSubmitting, effortEditor == nil else { return [] }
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

  private var selectableRows: [HarnessModelPopoverRow] {
    content.rows.filter {
      $0.action != nil && ($0.isEnabled || (!isSubmitting && defaultEffort(of: $0) != nil))
    }
  }

  private var selectableIds: [String] { selectableRows.map(\.id) }

  private var currentRowId: String? { content.rows.first(where: \.isCurrent)?.id }

  func move(_ direction: Int) {
    if let effortEditor {
      effortSelection.move(direction, in: effortEditor.content.rows)
      return
    }
    let ids = selectableIds
    guard !ids.isEmpty else { return }
    guard let current = selection.value, let index = ids.firstIndex(of: current) else {
      selection.value = direction < 0 ? ids.last : ids.first
      return
    }
    selection.value = ids[(index + direction + ids.count) % ids.count]
  }

  func jump(_ direction: Int) {
    if let effortEditor {
      effortSelection.jump(direction, in: effortEditor.content.rows)
      return
    }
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

  func escape() {
    if effortEditor == nil { onDismiss?() } else { closeEfforts() }
  }

  func activate() {
    if effortEditor != nil {
      saveEffort()
      return
    }
    guard !isSubmitting, let id = selection.value,
      let row = content.rows.first(where: { $0.id == id }), row.isEnabled,
      let action = row.action
    else { return }
    switch action {
    case .confirmCurrent:
      submit((), to: target.confirmCurrent, as: .effort)
    case .openSettings(let kind):
      onDismiss?()
      target.openAdapterSettings(kind)
    case .select(let selection):
      submit(selection, to: target.applySelection, as: .model(selection.kind))
    }
  }

  private func submit<Input>(
    _ input: Input,
    to apply: HarnessTargetApply<Input, HarnessModelTargetResult>,
    as submission: Submission
  ) {
    lastError = nil
    switch apply {
    case .sync(let apply):
      isApplyingSync = true
      let result = apply(input)
      isApplyingSync = false
      applyExternalResult(result)
    case .async(let apply):
      let detached = makeDetachedResultRoute?()
      self.submission = submission
      rebuild(.preserve)
      Task { @MainActor [weak self] in
        let result = await apply(input)
        guard let self, self.isFront() else {
          detached?(result)
          return
        }
        self.submission = nil
        self.applyExternalResult(result)
      }
    }
  }

  func applyExternalResult(_ result: HarnessModelTargetResult) {
    switch result {
    case .switched, .kept:
      if effortEditor == nil { onDismiss?() }
    case .rejected(let reason):
      lastError = HarnessTextSanitizer.sanitizeErrorMessage(
        reason, fallback: localization.string(.harnessModelPaletteErrorFallback))
      sync()
      rebuild(.preserve)
    }
  }

  private func rebuild(_ mode: PlacementMode) {
    let previousCurrent = currentRowId
    content = HarnessModelPopoverRows.build(
      .init(
        catalog: catalog, state: state, query: query, isDraft: target.isDraft,
        isSubmitting: isSubmitting, probeStatuses: probeStatuses,
        policy: target.policy.context(
          quotasByKind: quotasByKind,
          modelHints: target.isDraft ? catalog.entry(for: .claude).resolvedOptions.quotaHints : nil,
          now: target.previewNow ?? Date())),
      localization: localization)
    let selectable = selectableRows
    let confirmableAuto = selectable.first { $0.isEnabled && $0.isAutoSelectable }?.id
    let firstAuto = confirmableAuto ?? selectable.first(where: \.isAutoSelectable)?.id
    let restingSelection =
      selectable.first(where: \.isCurrent)?.id
      ?? (target.isDraft && query.isEmpty ? nil : confirmableAuto)
    switch mode {
    case .initial:
      selection.value = restingSelection
    case .queryChange:
      selection.value = query.isEmpty ? restingSelection : firstAuto
    case .preserve:
      selection.follow(from: previousCurrent, to: currentRowId)
      let keepsSelection = isSubmitting ? content.rows : selectable
      if !keepsSelection.contains(where: { $0.id == selection.value }) {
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
