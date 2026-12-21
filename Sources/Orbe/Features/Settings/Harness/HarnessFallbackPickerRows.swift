import SwiftUI

/// 優先順へ候補を追加・置換する検索付きピッカー（全体・役割共通）の行構築。登録できるのは具体的な
/// `(cli, model)` だけで、CLI 既定は出さない。
enum HarnessFallbackPickerRows {
  enum Mode: Equatable {
    case add
    case replace(Int)
  }

  enum RowKind: Equatable {
    case header
    case info
    case option(HarnessFallbackCandidate)
    /// 置換中の現在値（確定しても変えない）。
    case current
    case fetch(HarnessAgentKind)
    case create(HarnessFallbackCandidate)
  }

  struct Input {
    let query: String
    let chain: [HarnessFallbackCandidate]
    let mode: Mode
    let catalog: HarnessModelCatalogSnapshot
    let probeStatuses: [HarnessAgentKind: HarnessModelProbeStatus]
    let canFetchModels: Bool
    /// 見出しの使用率・温存（アダプタの可否は含めない）。
    let policy: HarnessFallbackPolicyContext
    let l10n: LocalizationStore
  }

  struct BuildResult {
    var kinds: [RowKind] = []
    var items: [PaletteModel.RowItem] = []

    fileprivate mutating func append(_ kind: RowKind, _ item: PaletteModel.RowItem) {
      kinds.append(kind)
      items.append(item)
    }
  }

  static func build(_ input: Input) -> BuildResult {
    let query = HarnessModelPopoverRows.Query(input.query)
    let builder = PickerBuilder(input: input, query: query)
    var result = BuildResult()
    var matchedOptionCount = 0
    for entry in input.catalog.entries where query.admits(entry.kind) {
      matchedOptionCount += builder.appendSection(entry, into: &result)
    }
    if matchedOptionCount == 0, query.scopedKind == nil, builder.acceptsFreeModelId {
      for entry in input.catalog.entries {
        builder.appendCreateOnlySection(entry.kind, into: &result)
      }
    }
    if result.items.isEmpty {
      result.append(
        .info,
        PaletteModel.RowItem(
          label: input.l10n.string(.settingsHarnessFallbackPickerNoMatch), enabled: false))
    }
    return result
  }

  /// 開いた直後の選択（置換なら現在値、追加なら先頭の選択可能行）。
  static func initialSelection(_ result: BuildResult) -> Int? {
    result.kinds.firstIndex(of: .current) ?? result.items.firstIndex(where: \.enabled)
  }
}

private struct PickerBuilder {
  let input: HarnessFallbackPickerRows.Input
  let query: HarnessModelPopoverRows.Query

  private var l10n: LocalizationStore { input.l10n }

  /// CLI 名だけではない、登録できるモデル ID が入力されているか。
  var acceptsFreeModelId: Bool {
    !query.rawTerm.isEmpty && HarnessCatalogIdentifier.isValidModelName(query.rawTerm)
      && HarnessAgentKind(rawValue: query.term) == nil
  }

  private var currentCandidate: HarnessFallbackCandidate? {
    guard case .replace(let index) = input.mode, input.chain.indices.contains(index) else {
      return nil
    }
    return input.chain[index]
  }

  private func matches(_ kind: HarnessAgentKind, _ text: String) -> Bool {
    query.listsWholeSection(kind) || text.lowercased().contains(query.term)
  }

  /// 1 CLI 分の見出しと行を足し、検索に一致したモデル行の数を返す。
  func appendSection(
    _ entry: HarnessModelCatalogEntry,
    into result: inout HarnessFallbackPickerRows.BuildResult
  ) -> Int {
    let kind = entry.kind
    var body = HarnessFallbackPickerRows.BuildResult()
    let options = query.filterOptions(entry.options, kind: kind)
    let quota = input.policy.quotasByKind[kind] ?? .idle(kind)
    let activePools = quota.activePools(at: input.policy.now)
    let splitsPools = kind == .agy && activePools.count >= 2
    if splitsPools {
      for pool in activePools {
        let poolOptions = options.filter { option in
          quota.applicablePools(forModel: option.value, at: input.policy.now).first?.id == pool.id
        }
        guard !poolOptions.isEmpty else { continue }
        body.append(.header, poolHeaderRow(pool, kind: kind))
        poolOptions.forEach { appendOption($0, kind: kind, into: &body) }
      }
      let rest = options.filter { option in
        quota.applicablePools(forModel: option.value, at: input.policy.now).isEmpty
      }
      rest.forEach { appendOption($0, kind: kind, into: &body) }
    } else {
      options.forEach { appendOption($0, kind: kind, into: &body) }
    }
    if entry.options.isEmpty, !entry.isAdapterAvailable, query.listsWholeSection(kind) {
      body.append(
        .info,
        PaletteModel.RowItem(
          label: l10n.string(.settingsHarnessFallbackStatusUninstalled), enabled: false))
    }
    appendFetchRows(entry, into: &body)
    if query.scopedKind == kind, acceptsFreeModelId,
      !entry.options.contains(where: {
        $0.value.lowercased() == query.term
          || HarnessModelPairParts.displayModelName(kind: kind, model: $0.value, limit: 120)?
            .lowercased() == query.term
      })
    {
      appendCreate(kind, into: &body)
    }
    guard !body.items.isEmpty else { return 0 }
    let headerPool = splitsPools ? nil : quota.primaryPool(forModel: nil, at: input.policy.now)
    result.append(.header, sectionHeaderRow(kind, pool: headerPool))
    result.kinds += body.kinds
    result.items += body.items
    return options.count
  }

  /// どの CLI にも一致しないモデル ID を、CLI を明示して追加させる。
  func appendCreateOnlySection(
    _ kind: HarnessAgentKind,
    into result: inout HarnessFallbackPickerRows.BuildResult
  ) {
    result.append(.header, sectionHeaderRow(kind, pool: nil))
    appendCreate(kind, into: &result)
  }

  private func appendOption(
    _ option: HarnessModelCatalogOption,
    kind: HarnessAgentKind,
    into result: inout HarnessFallbackPickerRows.BuildResult
  ) {
    let candidate = HarnessFallbackCandidate(kind: kind, model: option.value)
    let title =
      HarnessModelPairParts.displayModelName(kind: kind, model: option.value, limit: 120)
      ?? option.displayValue
    if candidate == currentCandidate {
      result.append(.current, optionRow(title: title, isCurrent: true, trailing: nil))
    } else if input.chain.contains(candidate) {
      result.append(
        .info,
        optionRow(
          title: title, isCurrent: false,
          trailing: l10n.string(.settingsHarnessFallbackPickerAdded), enabled: false))
    } else {
      result.append(.option(candidate), optionRow(title: title, isCurrent: false, trailing: nil))
    }
  }

  private func appendCreate(
    _ kind: HarnessAgentKind,
    into result: inout HarnessFallbackPickerRows.BuildResult
  ) {
    let candidate = HarnessFallbackCandidate(kind: kind, model: query.rawTerm)
    let title = l10n.format(
      .settingsHarnessFallbackPickerCreate, kind.rawValue,
      HarnessCatalogPresentation.safeDisplayName(query.rawTerm))
    if candidate == currentCandidate {
      result.append(.current, optionRow(title: title, isCurrent: true, trailing: nil))
      return
    }
    let isAdded = input.chain.contains(candidate)
    let content = HarnessPickerRowView(
      title: title, isMono: false, isCurrent: false, leadingGlyph: .plus,
      trailing: isAdded ? l10n.string(.settingsHarnessFallbackPickerAdded) : nil,
      isEnabled: !isAdded)
    result.append(
      isAdded ? .info : .create(candidate),
      PaletteModel.RowItem(label: title, enabled: !isAdded, customContent: AnyView(content)))
  }

  private func appendFetchRows(
    _ entry: HarnessModelCatalogEntry,
    into result: inout HarnessFallbackPickerRows.BuildResult
  ) {
    let kind = entry.kind
    guard input.canFetchModels, entry.isAdapterAvailable, entry.optionSource == .none else {
      return
    }
    let isFetching = input.probeStatuses[kind] == .fetching
    let label = l10n.string(
      isFetching ? .harnessModelPopoverFetchingModels : .harnessModelPopoverFetchModels)
    if matches(kind, label) {
      let content = HarnessPickerRowView(
        title: label, isMono: false, isCurrent: false,
        leadingGlyph: isFetching ? nil : .refresh, showsSpinner: isFetching, trailing: nil,
        isEnabled: !isFetching)
      result.append(
        isFetching ? .info : .fetch(kind),
        PaletteModel.RowItem(label: label, enabled: !isFetching, customContent: AnyView(content)))
    }
    if query.listsWholeSection(kind), case .failed(let message) = input.probeStatuses[kind] {
      result.append(
        .info,
        PaletteModel.RowItem(
          label: HarnessTextSanitizer.sanitizeErrorMessage(
            message, fallback: l10n.string(.harnessModelPaletteErrorFallback)),
          enabled: false, failure: true))
    }
  }

  private func optionRow(
    title: String, isCurrent: Bool, trailing: String?, enabled: Bool = true
  ) -> PaletteModel.RowItem {
    let content = HarnessPickerRowView(
      title: title, isMono: true, isCurrent: isCurrent, leadingGlyph: nil, trailing: trailing,
      isEnabled: enabled)
    return PaletteModel.RowItem(label: title, enabled: enabled, customContent: AnyView(content))
  }

  private func sectionHeaderRow(
    _ kind: HarnessAgentKind, pool: HarnessQuotaPool?
  ) -> PaletteModel.RowItem {
    let status = pool.map {
      HarnessFallbackStatusText.pool($0, kind: kind, policy: input.policy, l10n: l10n)
    }
    let content = HarnessPickerHeaderView(title: kind.rawValue, isPool: false, status: status)
    return PaletteModel.RowItem(
      label: kind.rawValue, enabled: false, sectionHeader: true, customContent: AnyView(content))
  }

  private func poolHeaderRow(_ pool: HarnessQuotaPool, kind: HarnessAgentKind)
    -> PaletteModel.RowItem
  {
    let quota = input.policy.quotasByKind[kind] ?? .idle(kind)
    let title = HarnessUsagePresentation.poolLabel(poolId: pool.id, quota: quota)
    let content = HarnessPickerHeaderView(
      title: title, isPool: true,
      status: HarnessFallbackStatusText.pool(pool, kind: kind, policy: input.policy, l10n: l10n))
    return PaletteModel.RowItem(
      label: title, enabled: false, sectionHeader: true, customContent: AnyView(content))
  }
}

/// ピッカーの CLI 見出し（mono・大文字なし）と agy のプール小見出し。右端に使用率・温存を出す。
struct HarnessPickerHeaderView: View {
  let title: String
  let isPool: Bool
  let status: HarnessFallbackStatusText?

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      Text(verbatim: title)
        .font(isPool ? Font.theme.harnessPopoverPoolLabel : Font.theme.harnessPopoverSection)
        .foregroundStyle(Color.theme.harnessTextSubtle)
        .lineLimit(1)
      Spacer(minLength: 0)
      if let status, !status.text.isEmpty {
        Text(verbatim: status.text)
          .font(Font.theme.harnessPopoverSectionMeta)
          .foregroundStyle(status.tone.color)
          .lineLimit(1)
      }
    }
    .padding(.leading, isPool ? Theme.Layout.harnessPopoverPoolPadLeading : 0)
  }
}

/// ピッカーの 1 行（現在値の印・モデル名・右端の補足）。行頭の印の枠は印が無いときも幅を保つ。
struct HarnessPickerRowView: View {
  let title: String
  let isMono: Bool
  let isCurrent: Bool
  let leadingGlyph: MarkGlyphKind?
  var showsSpinner = false
  let trailing: String?
  let isEnabled: Bool

  var body: some View {
    HStack(spacing: Theme.Layout.harnessPopoverRowGap) {
      ZStack {
        if showsSpinner {
          StatusGlyphView(kind: .working, size: Theme.Layout.harnessPopoverCheckGlyph)
        } else if isCurrent {
          MarkGlyph(
            kind: .success, width: Theme.Layout.harnessPopoverCheckGlyph,
            color: Color.theme.accentBright)
        } else if let leadingGlyph {
          MarkGlyph(
            kind: leadingGlyph, width: Theme.Layout.harnessPopoverActionGlyph,
            color: Color.theme.harnessTextSubtle)
        }
      }
      .frame(width: Theme.Layout.harnessPopoverCheckWidth)
      Text(verbatim: title)
        .font(isMono ? Font.theme.harnessPopoverRowMono : Font.theme.harnessPopoverRowAction)
        .foregroundStyle(isCurrent ? Color.theme.textPrimary : Color.theme.textSecondary)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 0)
      if let trailing {
        Text(verbatim: trailing)
          .font(Font.theme.harnessPopoverRowSub)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .lineLimit(1)
      }
    }
    .opacity(isEnabled ? 1 : Theme.Opacity.harnessPopoverRowDisabled)
  }
}
