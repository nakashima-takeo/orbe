import SwiftUI

/// カード直結の統合モデルポップオーバー。全 3 CLI の候補を 1 つの検索欄で絞り込み、同一 CLI はモデル切替、
/// 別 CLI は親ハンドオフとして `HarnessModelPaletteTarget` へ確定する。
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
  /// 前面に居るあいだ `true`。閉じたあとに届いた切替結果は確定時に作った受け口へ回す。
  var isFront: () -> Bool = { true }
  /// 確定の時点で、閉じたあとに完了した切替の結果の受け口を作る（その時点の状態を受け口が覚える）。
  var makeDetachedResultRoute: (() -> (HarnessModelTargetResult) -> Void)?

  @ObservationIgnored private let localization: LocalizationStore
  /// 同期の適用中か（適用が起こす投影の更新から `sync()` へ再入させない）。
  @ObservationIgnored private var isApplyingSync = false

  /// 対象が既に消えている（`readState() == nil`）ときは `nil`。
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

  /// 対象の状態・カタログ（候補・現在の CLI）・利用枠・判定材料・モデル候補の取得状態へ追従する。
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

  /// モデル候補を取得する（結果は取得状態とキャッシュの変化を受けた `sync()` で一覧へ反映する）。
  func fetchModels(for kind: HarnessAgentKind, force: Bool) {
    guard let store = target.modelProbeStore else { return }
    Task { @MainActor in _ = await store.fetchModelsAfterInstall(for: kind, force: force) }
  }

  /// モデルポップオーバー表示中の `⌘R` による候補取得・再取得。
  /// 選択行の CLI が取得／再取得対象ならその CLI のみ（取得中なら何もしない）、それ以外は表示中の未取得 CLI を優先し、
  /// 未取得が無く未選択のときだけ表示中の再取得可能 CLI を再取得する。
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

  // MARK: - 選択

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

  // MARK: - 確定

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

  /// 切替結果を反映する（閉じたあとに完了した切替を、開き直した前面のポップオーバーが受けるときも通る）。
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

  // MARK: - 組み立て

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
    // ドラフトで現在行が無い（未導入の CLI を選択中）ときは選択なしで開き、他の CLI へ誤って確定させない。
    let restingSelection =
      enabled.first(where: \.isCurrent)?.id ?? (target.isDraft ? nil : firstAuto)
    switch mode {
    case .initial:
      selection.value = restingSelection
    case .queryChange:
      selection.value = query.isEmpty ? restingSelection : firstAuto
    case .preserve:
      // 切替中は全行が止まるが、拒否されたら同じ候補を再送信できるよう確定した行に選択を残す。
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
    case .approvalPolicySwitching: localization.string(.harnessModelBlockerApprovalSwitching)
    case .notReady: localization.string(.harnessModelBlockerNotReady)
    case .turnActive: localization.string(.harnessModelBlockerTurnActive)
    }
  }
}
