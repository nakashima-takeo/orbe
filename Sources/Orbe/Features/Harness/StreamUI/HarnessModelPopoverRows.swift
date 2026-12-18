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
  }

  /// 検索語の解釈。`<cli> <語>` は 1 CLI への絞り込み。
  struct Query: Equatable {
    let scopedKind: HarnessAgentKind?
    /// 小文字化した照合語。
    let term: String
    /// 照合語の原文（任意モデル ID の指定に使う）。
    let rawTerm: String

    init(_ text: String) {
      let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if let space = trimmed.firstIndex(of: " "),
        let kind = HarnessAgentKind(rawValue: trimmed[..<space].lowercased())
      {
        let rest = trimmed[space...].trimmingCharacters(in: .whitespaces)
        scopedKind = kind
        rawTerm = rest
      } else {
        scopedKind = nil
        rawTerm = trimmed
      }
      term = rawTerm.lowercased()
    }

    var isEmpty: Bool { scopedKind == nil && term.isEmpty }

    /// CLI 名そのもの（前方一致）を検索しているか。
    func namesKind(_ kind: HarnessAgentKind) -> Bool {
      scopedKind == nil && !term.isEmpty && kind.rawValue.hasPrefix(term)
    }

    func admits(_ kind: HarnessAgentKind) -> Bool {
      scopedKind == nil || scopedKind == kind
    }
  }

  static func build(_ input: Input, localization: LocalizationStore) -> HarnessModelPopoverContent {
    let query = Query(input.query)
    let builder = Builder(input: input, query: query, l10n: localization)
    var sections = input.catalog.entries.compactMap(builder.section(for:))
    let matchCount = sections.reduce(0) { $0 + $1.rows.count(where: { $0.style != .setup }) }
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
    return HarnessModelPopoverContent(sections: sections, emptyMessage: emptyMessage)
  }

  private static func merge(
    _ sections: [HarnessModelPopoverSection],
    with fallback: [HarnessModelPopoverSection]
  ) -> [HarnessModelPopoverSection] {
    var byKind = Dictionary(uniqueKeysWithValues: sections.map { ($0.kind, $0) })
    for extra in fallback {
      if let base = byKind[extra.kind] {
        byKind[extra.kind] = HarnessModelPopoverSection(
          kind: base.kind, blockReason: base.blockReason, showsQuota: base.showsQuota,
          quotaModel: base.quotaModel, rows: base.rows + extra.rows)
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
    let rows: [HarnessModelPopoverRow]
    var showsQuota = true
    var quotaModel = entry.kind == state.currentKind ? state.currentModel : entry.defaultModel
    // 稼働中の親は起動済みのアダプタで同一 CLI 内の切替ができるため、診断結果より実候補を優先する。
    if entry.requiresAdapterSetup, !entry.isCurrentRoot {
      rows = setupRows(entry)
      showsQuota = false
      quotaModel = nil
    } else if entry.isUncachedAvailable {
      rows = uncachedRows(entry)
    } else if entry.options.isEmpty {
      rows = emptyRows(entry)
    } else {
      rows = optionRows(entry)
    }
    guard !rows.isEmpty else { return nil }
    return HarnessModelPopoverSection(
      kind: entry.kind, blockReason: blockReason(for: entry.kind),
      showsQuota: showsQuota, quotaModel: quotaModel, rows: rows)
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
        isCurrent: false, showsDefaultBadge: false,
        action: .openSettings(entry.kind), isEnabled: true,
        isAutoSelectable: !blocksAllModels)
    ]
  }

  private func uncachedRows(_ entry: HarnessModelCatalogEntry) -> [HarnessModelPopoverRow] {
    let kind = entry.kind
    let enabled = modelRowsEnabled(kind)
    let isDraftCurrent = input.isDraft && state.currentKind == kind
    var rows: [HarnessModelPopoverRow] = []
    if isDraftCurrent, state.currentModelIsExplicit, let current = state.currentModel,
      matches(kind, current)
    {
      rows.append(
        HarnessModelPopoverRow(
          id: "\(kind.rawValue)/current", kind: kind, style: .model,
          label: HarnessTextSanitizer.sanitizeTitle(current, limit: 120), trailing: nil,
          isCurrent: true, showsDefaultBadge: false, action: .closeCurrent,
          isEnabled: enabled, isAutoSelectable: true))
    }
    let defaultLabel = l10n.format(
      input.isDraft ? .harnessModelPopoverDraftDefault : .harnessModelPopoverStartDefault,
      kind.rawValue)
    if listsWholeSection(kind) || matches(kind, defaultLabel, entry.defaultModel) {
      let isCurrent = isDraftCurrent && !state.currentModelIsExplicit
      rows.append(
        HarnessModelPopoverRow(
          id: "\(kind.rawValue)/default", kind: kind, style: .phrase, label: defaultLabel,
          trailing: entry.defaultModel.map { HarnessTextSanitizer.sanitizeTitle($0, limit: 120) }
            ?? l10n.string(.harnessModelPopoverUncached),
          isCurrent: isCurrent, showsDefaultBadge: entry.isDefaultAgent,
          action: isCurrent
            ? .closeCurrent
            : .select(.init(kind: kind, model: .defaultModel(entry.defaultModel))),
          isEnabled: enabled, isAutoSelectable: true))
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
        showsDefaultBadge: false, action: nil, isEnabled: false, isAutoSelectable: false)
    ]
  }

  private func optionRows(_ entry: HarnessModelCatalogEntry) -> [HarnessModelPopoverRow] {
    let kind = entry.kind
    let enabled = modelRowsEnabled(kind)
    let current = kind == state.currentKind ? state.currentModel : nil
    var rows = customRows(entry, current: current, enabled: enabled)
    for option in filtered(entry.options, kind: kind) {
      let isCurrent = current == option.value
      rows.append(
        HarnessModelPopoverRow(
          id: "\(kind.rawValue)/option/\(option.value)", kind: kind, style: .model,
          label: option.displayValue, trailing: nil, isCurrent: isCurrent,
          showsDefaultBadge: entry.isDefaultAgent && entry.defaultModel == option.value,
          action: isCurrent
            ? .closeCurrent : .select(.init(kind: kind, model: .explicit(option.value))),
          isEnabled: enabled, isAutoSelectable: true))
    }
    return rows
  }

  /// 候補一覧に無い既定モデル（設定由来）と、ドラフトで明示指定した候補外のモデルの行。
  /// 両者が同じ ID なら 1 行にまとめる。既定モデルの行は、ライブ・ドラフトとも既定モデルとして適用する。
  private func customRows(
    _ entry: HarnessModelCatalogEntry,
    current: String?,
    enabled: Bool
  ) -> [HarnessModelPopoverRow] {
    let kind = entry.kind
    let isListed = { (id: String) in entry.options.contains { $0.value == id } }
    let customDefaultId = entry.defaultModel.flatMap {
      !entry.isCurrentRoot && !isListed($0) ? $0 : nil
    }
    let customDraftCurrentId = state.currentModel.flatMap {
      input.isDraft && state.currentKind == kind && state.currentModelIsExplicit && !isListed($0)
        ? $0 : nil
    }
    func row(
      _ slot: String, _ modelId: String, _ isCurrent: Bool, _ badge: Bool,
      _ action: HarnessModelPopoverRow.Action
    ) -> HarnessModelPopoverRow {
      HarnessModelPopoverRow(
        id: "\(kind.rawValue)/\(slot)", kind: kind, style: .model,
        label: HarnessTextSanitizer.sanitizeTitle(modelId, limit: 120), trailing: nil,
        isCurrent: isCurrent, showsDefaultBadge: badge, action: action,
        isEnabled: enabled, isAutoSelectable: true)
    }
    if let customDefaultId, customDefaultId == customDraftCurrentId {
      guard matches(kind, customDefaultId) else { return [] }
      return [row("default", customDefaultId, true, entry.isDefaultAgent, .closeCurrent)]
    }
    var rows: [HarnessModelPopoverRow] = []
    if let customDraftCurrentId, matches(kind, customDraftCurrentId) {
      rows.append(row("current", customDraftCurrentId, true, false, .closeCurrent))
    }
    if let customDefaultId, matches(kind, customDefaultId) {
      let isCurrent =
        input.isDraft
        ? state.currentKind == kind && !state.currentModelIsExplicit
        : current == customDefaultId
      rows.append(
        row(
          "default", customDefaultId, isCurrent, entry.isDefaultAgent,
          isCurrent
            ? .closeCurrent : .select(.init(kind: kind, model: .defaultModel(customDefaultId)))))
    }
    return rows
  }

  /// どの CLI にも一致しなかった語を、未キャッシュ CLI への任意モデル ID 指定として提示する（初期選択には置かない）。
  func fallbackSections(query: HarnessModelPopoverRows.Query) -> [HarnessModelPopoverSection] {
    guard query.scopedKind == nil, isFallbackModelId(query.rawTerm) else { return [] }
    return input.catalog.entries.filter(\.isUncachedAvailable).map { entry in
      HarnessModelPopoverSection(
        kind: entry.kind, blockReason: blockReason(for: entry.kind), showsQuota: true,
        quotaModel: entry.defaultModel,
        rows: [customRow(kind: entry.kind, modelId: query.rawTerm, autoSelectable: false)])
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
      trailing: nil, isCurrent: false, showsDefaultBadge: false,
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
