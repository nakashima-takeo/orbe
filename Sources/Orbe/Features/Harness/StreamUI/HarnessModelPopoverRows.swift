import Foundation

/// カタログ・現在状態・検索語から統合モデルポップオーバーの行を組み立てる純粋ビルダー。
enum HarnessModelPopoverRows {
  struct Input {
    let catalog: HarnessModelCatalogSnapshot
    let state: HarnessModelTargetState
    let query: String
    let isDraft: Bool
    /// 切替実行中（全モデル行を止める）。
    let isSubmitting: Bool
    let quotasByKind: [HarnessAgentKind: HarnessCLIQuota]
    let probeStatuses: [HarnessAgentKind: HarnessModelProbeStatus]
    /// 使用量・温存による自動選択可否の判定材料（アダプタの可否は含めない）。
    let policy: HarnessFallbackPolicyContext
    var now: Date { policy.now }
  }

  static func build(_ input: Input, localization: LocalizationStore) -> HarnessModelPopoverContent {
    let query = Query(input.query)
    let builder = Builder(input: input, query: query, l10n: localization)
    var sections = input.catalog.entries.compactMap(builder.section(for:))
    let matchCount = sections.reduce(0) {
      $0 + $1.rows.count(where: { $0.style != .setup && $0.style != .error })
    }
    var emptyMessage: String?
    if matchCount == 0, !query.isEmpty {
      let fallback = builder.fallbackSections(query: query)
      if fallback.isEmpty {
        emptyMessage = builder.noMatchMessage(query: query)
      } else {
        sections = merge(sections, with: fallback)
      }
    }
    if sections.isEmpty, emptyMessage == nil {
      emptyMessage = localization.string(.harnessModelPaletteNoMatch)
    }
    return HarnessModelPopoverContent(
      sections: sections, emptyMessage: emptyMessage, threshold: input.policy.threshold)
  }

  private static func merge(
    _ sections: [HarnessModelPopoverSection],
    with fallback: [HarnessModelPopoverSection]
  ) -> [HarnessModelPopoverSection] {
    var byKind = Dictionary(uniqueKeysWithValues: sections.map { ($0.kind, $0) })
    for extra in fallback {
      if let base = byKind[extra.kind] {
        byKind[extra.kind] = HarnessModelPopoverSection(
          kind: base.kind, blockReason: base.blockReason, headerPool: base.headerPool,
          isHeaderPoolReserved: base.isHeaderPoolReserved,
          showsRefreshButton: base.showsRefreshButton, isFetching: base.isFetching,
          groups: base.groups + extra.groups)
      } else {
        byKind[extra.kind] = extra
      }
    }
    return HarnessAgentKind.allCases.compactMap { byKind[$0] }
  }
}

private struct Builder {
  let input: HarnessModelPopoverRows.Input
  let query: HarnessModelPopoverRows.Query
  let l10n: LocalizationStore

  private var state: HarnessModelTargetState { input.state }

  /// 同一 CLI 内の切替も止める（Stage 1）。
  private var blocksAllModels: Bool { input.isSubmitting || state.modelSwitchBlocker != nil }

  private func blocksOtherCLI(_ kind: HarnessAgentKind) -> Bool {
    !input.isDraft && kind != state.currentKind && state.parentHandoffBlocker != nil
  }

  private func blockReason(for kind: HarnessAgentKind) -> String? {
    guard !blocksAllModels, blocksOtherCLI(kind) else { return nil }
    switch state.parentHandoffBlocker {
    case .pendingInquiries: return l10n.string(.harnessModelPopoverBlockedInquiries)
    case .activeChildrenOrWaits: return l10n.string(.harnessModelPopoverBlockedChildren)
    default: return nil
    }
  }

  private func modelRowsEnabled(_ kind: HarnessAgentKind) -> Bool {
    !blocksAllModels && !blocksOtherCLI(kind)
  }

  func section(for entry: HarnessModelCatalogEntry) -> HarnessModelPopoverSection? {
    guard query.admits(entry.kind) else { return nil }
    let kind = entry.kind
    let quota = input.quotasByKind[kind] ?? .idle(kind)
    let quotaModel = kind == state.currentKind ? state.currentModel : nil
    let primaryPool = quota.primaryPool(forModel: quotaModel, at: input.now)
    var headerPool = primaryPool
    let groups: [HarnessModelPopoverGroup]
    // 稼働中の親は起動済みのアダプタで同一 CLI 内の切替ができるため、診断結果より実候補を優先する。
    if entry.requiresAdapterSetup, !entry.isCurrentRoot {
      groups = singleGroup(kind, setupRows(entry))
      headerPool = nil
    } else if entry.isUncachedAvailable {
      let layout = HarnessModelPopoverRows.QuotaLayout(
        kind: kind, quota: quota, policy: input.policy, splitsPools: false,
        headerPool: primaryPool, reservedText: l10n.string(.harnessUsageReservedInline))
      groups = singleGroup(kind, uncachedRows(entry, layout: layout))
    } else if entry.options.isEmpty {
      groups = singleGroup(kind, emptyRows(entry))
    } else {
      let activePools = quota.activePools(at: input.now)
      let layout = HarnessModelPopoverRows.QuotaLayout(
        kind: kind, quota: quota, policy: input.policy,
        splitsPools: kind == .agy && activePools.count >= 2, headerPool: primaryPool,
        reservedText: l10n.string(.harnessUsageReservedInline))
      let lines = optionLines(entry, layout: layout)
      let failures = failureRows(kind)
      if layout.splitsPools, !lines.isEmpty {
        headerPool = nil
        groups = layout.groups(kind, lines: lines, pools: activePools, tail: failures)
      } else {
        groups = singleGroup(kind, lines.map(\.row) + failures)
      }
    }
    guard !groups.isEmpty else { return nil }
    return HarnessModelPopoverSection(
      kind: kind, blockReason: blockReason(for: kind), headerPool: headerPool,
      isHeaderPoolReserved: headerPool.map { isReserved(kind, $0.id) } ?? false,
      showsRefreshButton: entry.optionSource == .cached && entry.isAdapterAvailable
        && !entry.isCurrentRoot && !input.isSubmitting
        && !(kind == .agy && entry.hasAuthoritativeCache),
      isFetching: input.probeStatuses[kind] == .fetching,
      groups: groups)
  }

  private func isReserved(_ kind: HarnessAgentKind, _ poolId: String) -> Bool {
    input.policy.reservedPools.contains(HarnessQuotaPoolKey(kind: kind, poolId: poolId))
  }

  private func singleGroup(
    _ kind: HarnessAgentKind,
    _ rows: [HarnessModelPopoverRow]
  ) -> [HarnessModelPopoverGroup] {
    rows.isEmpty ? [] : [HarnessModelPopoverGroup(id: kind.rawValue, pool: nil, rows: rows)]
  }

  private func listsWholeSection(_ kind: HarnessAgentKind) -> Bool {
    query.isEmpty || query.namesKind(kind) || (query.scopedKind == kind && query.term.isEmpty)
  }

  private func setupRows(_ entry: HarnessModelCatalogEntry) -> [HarnessModelPopoverRow] {
    guard listsWholeSection(entry.kind) else { return [] }
    let isMissing: Bool
    if case .adapterNotInstalled = entry.adapterError {
      isMissing = true
    } else {
      isMissing = false
    }
    return [
      HarnessModelPopoverRow(
        id: "\(entry.kind.rawValue)/setup", kind: entry.kind, style: .setup,
        label: l10n.string(
          isMissing ? .harnessModelPopoverAdapterMissing : .harnessModelPopoverAdapterError),
        trailing: l10n.string(.harnessModelPopoverOpenSettings),
        isCurrent: false,
        action: .openSettings(entry.kind), isEnabled: true,
        isAutoSelectable: !blocksAllModels)
    ]
  }

  private func uncachedRows(
    _ entry: HarnessModelCatalogEntry,
    layout: HarnessModelPopoverRows.QuotaLayout
  ) -> [HarnessModelPopoverRow] {
    let kind = entry.kind
    let enabled = modelRowsEnabled(kind)
    let isDraftCurrent = input.isDraft && state.currentKind == kind
    var rows: [HarnessModelPopoverRow] = []
    if isDraftCurrent, let current = state.currentModel, matches(kind, current) {
      let spec = HarnessModelPopoverRows.ModelRowSpec(
        id: "\(kind.rawValue)/current", kind: kind, modelId: current, isCurrent: true,
        action: .closeCurrent)
      rows.append(layout.line(spec, enabled: enabled).row)
    }
    let defaultLabel = l10n.format(
      input.isDraft ? .harnessModelPopoverDraftDefault : .harnessModelPopoverStartDefault,
      kind.rawValue)
    if listsWholeSection(kind) || matches(kind, defaultLabel) {
      let isCurrent = isDraftCurrent && state.currentModel == nil
      rows.append(
        HarnessModelPopoverRow(
          id: "\(kind.rawValue)/default", kind: kind, style: .phrase, label: defaultLabel,
          trailing: l10n.string(.harnessModelPopoverUncached),
          isCurrent: isCurrent,
          action: isCurrent
            ? .closeCurrent : .select(.init(kind: kind, model: .cliDefault)),
          isEnabled: enabled, isAutoSelectable: true))
    }
    if let fetch = fetchRow(kind) {
      rows.append(fetch)
      rows += failureRows(kind)
    }
    if query.scopedKind == kind, !query.rawTerm.isEmpty,
      HarnessCatalogIdentifier.isValidModelName(query.rawTerm)
    {
      rows.append(customRow(kind: kind, modelId: query.rawTerm, autoSelectable: true))
    }
    return rows
  }

  private func emptyRows(_ entry: HarnessModelCatalogEntry) -> [HarnessModelPopoverRow] {
    guard listsWholeSection(entry.kind) else { return [] }
    return [
      HarnessModelPopoverRow(
        id: "\(entry.kind.rawValue)/empty", kind: entry.kind, style: .info,
        label: l10n.string(.harnessModelPaletteEmpty), trailing: nil, isCurrent: false,
        action: nil, isEnabled: false, isAutoSelectable: false)
    ]
  }

  /// モデル候補を取得する操作行（取得中はスピナーと進行中の文言に替える）。切替を伴わないため切替不可の理由では止めない。
  private func fetchRow(_ kind: HarnessAgentKind) -> HarnessModelPopoverRow? {
    let isFetching = input.probeStatuses[kind] == .fetching
    let label = l10n.string(
      isFetching ? .harnessModelPopoverFetchingModels : .harnessModelPopoverFetchModels)
    guard matches(kind, label) else { return nil }
    return HarnessModelPopoverRow(
      id: "\(kind.rawValue)/fetch", kind: kind, style: .action, label: label, trailing: nil,
      isCurrent: false, action: .fetchModels(kind),
      isEnabled: !isFetching && !input.isSubmitting, isAutoSelectable: false,
      isFetching: isFetching)
  }

  private func failureRows(_ kind: HarnessAgentKind) -> [HarnessModelPopoverRow] {
    guard listsWholeSection(kind), case .failed(let message) = input.probeStatuses[kind] else {
      return []
    }
    return [
      HarnessModelPopoverRow(
        id: "\(kind.rawValue)/fetch-error", kind: kind, style: .error,
        label: HarnessTextSanitizer.sanitizeErrorMessage(
          message, fallback: l10n.string(.harnessModelPaletteErrorFallback)),
        trailing: nil, isCurrent: false, action: nil,
        isEnabled: false, isAutoSelectable: false)
    ]
  }

  private func optionLines(
    _ entry: HarnessModelCatalogEntry,
    layout: HarnessModelPopoverRows.QuotaLayout
  ) -> [HarnessModelPopoverRows.ModelLine] {
    let kind = entry.kind
    let enabled = modelRowsEnabled(kind)
    let current = kind == state.currentKind ? state.currentModel : nil
    var lines = customLines(entry, current: current, enabled: enabled, layout: layout)
    for option in filtered(entry.options, kind: kind) {
      let isCurrent = current == option.value
      let spec = HarnessModelPopoverRows.ModelRowSpec(
        id: "\(kind.rawValue)/option/\(option.value)", kind: kind, modelId: option.value,
        label: option.displayValue, isCurrent: isCurrent,
        action: isCurrent
          ? .closeCurrent : .select(.init(kind: kind, model: .explicit(option.value))))
      lines.append(layout.line(spec, enabled: enabled))
    }
    return lines
  }

  /// ドラフトで指定した候補一覧に無いモデルの行。
  private func customLines(
    _ entry: HarnessModelCatalogEntry,
    current: String?,
    enabled: Bool,
    layout: HarnessModelPopoverRows.QuotaLayout
  ) -> [HarnessModelPopoverRows.ModelLine] {
    let kind = entry.kind
    guard input.isDraft, state.currentKind == kind, let current,
      !entry.options.contains(where: { $0.value == current }), matches(kind, current)
    else { return [] }
    let spec = HarnessModelPopoverRows.ModelRowSpec(
      id: "\(kind.rawValue)/current", kind: kind, modelId: current, isCurrent: true,
      action: .closeCurrent)
    return [layout.line(spec, enabled: enabled)]
  }

  private func customRow(
    kind: HarnessAgentKind,
    modelId: String,
    autoSelectable: Bool
  ) -> HarnessModelPopoverRow {
    let safe = HarnessTextSanitizer.sanitizeTitle(modelId, limit: 120)
    return HarnessModelPopoverRow(
      id: "\(kind.rawValue)/custom/\(modelId)", kind: kind, style: .phrase,
      label: l10n.format(
        input.isDraft ? .harnessModelPopoverDraftCustom : .harnessModelPopoverStartCustom,
        kind.rawValue, safe),
      trailing: nil, isCurrent: false,
      action: .select(.init(kind: kind, model: .explicit(modelId))),
      isEnabled: modelRowsEnabled(kind), isAutoSelectable: autoSelectable)
  }

  /// CLI 名一致・照合語の部分一致で行を残すか。
  private func matches(_ kind: HarnessAgentKind, _ texts: String?...) -> Bool {
    if listsWholeSection(kind) { return true }
    return texts.contains { $0?.lowercased().contains(query.term) == true }
  }

  /// 前方一致を優先して並べた候補。
  private func filtered(
    _ options: [HarnessModelCatalogOption],
    kind: HarnessAgentKind
  ) -> [HarnessModelCatalogOption] {
    if listsWholeSection(kind) { return options }
    let term = query.term
    let hits = options.filter {
      $0.value.lowercased().contains(term) || $0.displayName.lowercased().contains(term)
    }
    let isPrefix: (HarnessModelCatalogOption) -> Bool = {
      $0.value.lowercased().hasPrefix(term) || $0.displayName.lowercased().hasPrefix(term)
    }
    return hits.filter(isPrefix) + hits.filter { !isPrefix($0) }
  }
}

/// どの CLI にも一致しなかった語の扱い。
extension Builder {
  /// どの CLI にも一致しなかった語を、未キャッシュ CLI への任意モデル ID 指定として提示する（初期選択には置かない）。
  func fallbackSections(query: HarnessModelPopoverRows.Query) -> [HarnessModelPopoverSection] {
    guard query.scopedKind == nil, isFallbackModelId(query.rawTerm) else { return [] }
    return input.catalog.entries.filter(\.isUncachedAvailable).map { entry in
      let quota = input.quotasByKind[entry.kind] ?? .idle(entry.kind)
      let headerPool = quota.primaryPool(forModel: nil, at: input.now)
      return HarnessModelPopoverSection(
        kind: entry.kind, blockReason: blockReason(for: entry.kind),
        headerPool: headerPool,
        isHeaderPoolReserved: headerPool.map { isReserved(entry.kind, $0.id) } ?? false,
        showsRefreshButton: false, isFetching: false,
        groups: [
          HarnessModelPopoverGroup(
            id: "\(entry.kind.rawValue)/fallback", pool: nil,
            rows: [customRow(kind: entry.kind, modelId: query.rawTerm, autoSelectable: false)])
        ])
    }
  }

  func noMatchMessage(query: HarnessModelPopoverRows.Query) -> String {
    let hasUncached = input.catalog.entries.contains(where: \.isUncachedAvailable)
    guard hasUncached, query.scopedKind == nil, !isFallbackModelId(query.rawTerm) else {
      return l10n.string(.harnessModelPaletteNoMatch)
    }
    return l10n.format(
      .harnessModelPopoverInvalidModelId,
      HarnessTextSanitizer.sanitizeTitle(query.rawTerm, limit: 60))
  }

  private func isFallbackModelId(_ text: String) -> Bool {
    HarnessCatalogIdentifier.isValidModelName(text)
      && HarnessAgentKind(rawValue: text.lowercased()) == nil
  }
}
