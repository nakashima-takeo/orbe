import SwiftUI

/// 優先順 1 本（全体・役割共通）の行構築。並べ替え・削除はホバー操作と `⌥↑↓` / `⌫` の両方から呼ぶ。
enum HarnessFallbackPriorityRows {
  enum RowKind: Equatable {
    case info
    case candidate(Int)
    case add
    case createOverride
    case clearOverride
  }

  struct Input {
    /// この保存先の優先順。`nil` は workspace スコープでの未上書き（グローバルを継承）。
    let chain: [HarnessFallbackCandidate]?
    let isWorkspaceScope: Bool
    /// 未上書き時に右端へ出す、継承元の要約。
    let inheritedSummary: String
    /// 候補 0 件時の情報行。
    let emptyLabel: String
    /// 候補 0 件時に右端へ出す要約（役割では実効の全体順）。
    let emptySummary: String?
    let policy: HarnessFallbackPolicyContext
    let l10n: LocalizationStore
    let onMove: (Int, Int) -> Void
    let onRemove: (Int) -> Void
  }

  struct BuildResult {
    var kinds: [RowKind] = []
    var items: [PaletteModel.RowItem] = []
  }

  static func build(_ input: Input) -> BuildResult {
    var result = BuildResult()
    let l10n = input.l10n
    guard let chain = input.chain else {
      result.append(
        .info,
        infoRow(
          title: l10n.string(.settingsHarnessRoleInheritGlobal),
          summary: input.inheritedSummary))
      result.append(
        .createOverride,
        actionRow(title: l10n.string(.settingsHarnessFallbackCreateOverride), showsPlus: true))
      return result
    }
    if chain.isEmpty {
      result.append(.info, infoRow(title: input.emptyLabel, summary: input.emptySummary))
    } else {
      let resolution = HarnessFallbackEvaluator.resolve(chain: chain, policy: input.policy)
      for (index, candidate) in chain.enumerated() {
        result.append(
          .candidate(index),
          candidateRow(
            index: index, candidate: candidate,
            evaluation: resolution.evaluations[index],
            isSelected: resolution.selectedIndex == index, input: input))
      }
    }
    result.append(
      .add, actionRow(title: l10n.string(.settingsHarnessFallbackAdd), showsPlus: true))
    if input.isWorkspaceScope {
      result.append(
        .clearOverride,
        actionRow(title: l10n.string(.settingsHarnessFallbackClearOverride), showsPlus: false))
    }
    return result
  }

  /// 優先順の CLI 列の要約（`claude › codex › agy`。空は `なし`）。
  static func summary(_ chain: [HarnessFallbackCandidate], l10n: LocalizationStore) -> String {
    chain.isEmpty
      ? l10n.string(.settingsHarnessFallbackNone)
      : chain.map(\.kind.rawValue).joined(separator: " › ")
  }

  private static func candidateRow(
    index: Int,
    candidate: HarnessFallbackCandidate,
    evaluation: HarnessCandidateEvaluation,
    isSelected: Bool,
    input: Input
  ) -> PaletteModel.RowItem {
    let status = HarnessFallbackStatusText.candidate(
      evaluation, policy: input.policy, l10n: input.l10n)
    let content = HarnessPriorityRowView(
      number: index + 1, candidate: candidate, isLive: isSelected,
      isUsable: evaluation.isLaunchable, status: status)
    let count = input.chain?.count ?? 0
    let actions = HarnessPriorityRowActions(
      canMoveUp: index > 0, canMoveDown: index < count - 1, l10n: input.l10n,
      onMoveUp: { input.onMove(index, -1) },
      onMoveDown: { input.onMove(index, 1) },
      onRemove: { input.onRemove(index) })
    return PaletteModel.RowItem(
      label: "\(candidate.model) (\(candidate.kind.rawValue))",
      customContent: AnyView(content),
      stableId: "\(candidate.kind.rawValue):\(candidate.model)",
      trailingHoverActions: AnyView(actions))
  }

  private static func infoRow(title: String, summary: String?) -> PaletteModel.RowItem {
    let content = HarnessSettingsRowContent(
      title: title, trailingMeta: summary, inherited: true, showsChevron: false)
    return PaletteModel.RowItem(
      label: title, enabled: false, inherited: true, customContent: AnyView(content))
  }

  private static func actionRow(title: String, showsPlus: Bool) -> PaletteModel.RowItem {
    let content = HarnessPriorityActionRowView(title: title, showsPlus: showsPlus)
    return PaletteModel.RowItem(label: title, customContent: AnyView(content))
  }
}

extension HarnessFallbackPriorityRows.BuildResult {
  fileprivate mutating func append(
    _ kind: HarnessFallbackPriorityRows.RowKind, _ item: PaletteModel.RowItem
  ) {
    kinds.append(kind)
    items.append(item)
  }
}

/// 優先順の候補 1 行（番号・起動先の印・`model (cli)`・評価結果）。ホバー中は評価結果を隠し、操作は
/// `SelectableRow` の行末スロットへ譲る。
struct HarnessPriorityRowView: View {
  let number: Int
  let candidate: HarnessFallbackCandidate
  /// 今起動すると選ばれる候補（先頭から見た最初の利用可能候補）。
  let isLive: Bool
  let isUsable: Bool
  let status: HarnessFallbackStatusText

  @Environment(\.paletteRowHovered) private var isHovered

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      HStack(spacing: Theme.Layout.harnessPriorityLeadGap) {
        if isLive {
          Circle()
            .fill(Color.theme.accentBright)
            .frame(
              width: Theme.Layout.harnessPriorityLiveDot,
              height: Theme.Layout.harnessPriorityLiveDot)
        }
        Text(verbatim: "\(number)")
          .font(Font(Theme.Typography.harnessPriorityNumber as CTFont))
          .foregroundStyle(isLive ? Color.theme.accentBright : Color.theme.harnessTextSubtle)
      }
      .frame(width: Theme.Layout.harnessPriorityLeadWidth, alignment: .trailing)
      HarnessModelPairView(
        parts: HarnessModelPairParts.modelPair(kind: candidate.kind, model: candidate.model),
        font: Theme.Typography.harnessPopoverRowMono,
        modelColor: isUsable ? Color.theme.textSecondary : Color.theme.harnessTextSubtle,
        cliColor: Color.theme.harnessTextSubtle)
      Spacer(minLength: Theme.Space.tick)
      if !isHovered, !status.text.isEmpty {
        Text(verbatim: status.text)
          .font(Font(Theme.Typography.harnessPriorityMetric as CTFont))
          .foregroundStyle(status.tone.color)
          .lineLimit(1)
      }
    }
    .frame(minHeight: Theme.Layout.harnessPriorityActionSize)
  }
}

/// 優先順の候補行のホバー操作（上へ・下へ・削除）。
struct HarnessPriorityRowActions: View {
  let canMoveUp: Bool
  let canMoveDown: Bool
  let l10n: LocalizationStore
  let onMoveUp: () -> Void
  let onMoveDown: () -> Void
  let onRemove: () -> Void

  var body: some View {
    HStack(spacing: Theme.Layout.harnessPriorityActionGap) {
      HarnessPriorityIconButton(
        glyph: .arrowUp, isEnabled: canMoveUp, isDestructive: false,
        help: l10n.string(.settingsHarnessFallbackMoveUp), action: onMoveUp)
      HarnessPriorityIconButton(
        glyph: .arrowDown, isEnabled: canMoveDown, isDestructive: false,
        help: l10n.string(.settingsHarnessFallbackMoveDown), action: onMoveDown)
      HarnessPriorityIconButton(
        glyph: .failure, isEnabled: true, isDestructive: true,
        help: l10n.string(.settingsHarnessFallbackRemove), action: onRemove)
    }
  }
}

private struct HarnessPriorityIconButton: View {
  let glyph: MarkGlyphKind
  let isEnabled: Bool
  let isDestructive: Bool
  let help: String
  let action: () -> Void

  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      MarkGlyph(kind: glyph, width: Theme.Layout.harnessPriorityActionGlyph, color: glyphColor)
        .frame(
          width: Theme.Layout.harnessPriorityActionSize,
          height: Theme.Layout.harnessPriorityActionSize
        )
        .background(
          RoundedRectangle(cornerRadius: Theme.Radius.sm)
            .fill(fill)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(!isEnabled)
    .opacity(isEnabled ? 1 : Theme.Opacity.harnessPriorityActionDisabled)
    .onHover { isHovered = $0 }
    .help(help)
  }

  private var glyphColor: Color {
    guard isEnabled, isHovered else { return Color.theme.textMuted }
    return isDestructive ? Color.theme.danger : Color.theme.textPrimary
  }

  private var fill: Color {
    guard isEnabled, isHovered else { return .clear }
    return isDestructive ? Color.theme.tintRed : Color.theme.harnessPriorityActionHover
  }
}

/// 優先順の操作行（`+ 候補を追加` など）。
struct HarnessPriorityActionRowView: View {
  let title: String
  let showsPlus: Bool

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      if showsPlus {
        MarkGlyph(kind: .plus, width: 11, color: Color.theme.textMuted)
          .frame(width: Theme.Layout.harnessPriorityLeadWidth, alignment: .trailing)
      }
      Text(title)
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
      Spacer(minLength: 0)
    }
  }
}

/// 候補・プールの評価結果を 1 行に要約した文言と色。
struct HarnessFallbackStatusText: Equatable {
  enum Tone: Equatable {
    case subtle
    case waiting
    case danger

    var color: Color {
      switch self {
      case .subtle: Color.theme.harnessTextSubtle
      case .waiting: Color.theme.stateWaiting
      case .danger: Color.theme.danger
      }
    }
  }

  let text: String
  let tone: Tone

  static let empty = HarnessFallbackStatusText(text: "", tone: .subtle)

  /// 優先順の候補行の評価結果（未導入 → 設定エラー → 温存中 → 従量枠 → しきい値・上限 → 使用率）。
  /// 全候補の定額枠が使えないときに従量課金枠で使える候補のしきい値・上限は、待ち色で示す。
  static func candidate(
    _ evaluation: HarnessCandidateEvaluation,
    policy: HarnessFallbackPolicyContext,
    l10n: LocalizationStore
  ) -> Self {
    switch evaluation.unavailability {
    case .adapterUnavailable(let error):
      if case .adapterNotInstalled = error {
        return Self(text: l10n.string(.settingsHarnessFallbackStatusUninstalled), tone: .subtle)
      }
      return Self(text: l10n.string(.settingsHarnessFallbackStatusConfigError), tone: .danger)
    case .reserved:
      return Self(text: l10n.string(.harnessUsageReservedInline), tone: .subtle)
    case .quotaReached(_, let isHardLimit, _, let recoveryAt, _):
      if evaluation.usingOverage {
        return Self(text: l10n.string(.settingsHarnessFallbackStatusOverage), tone: .waiting)
      }
      return reached(
        isHardLimit: isHardLimit, recoveryAt: recoveryAt,
        tone: evaluation.canFallbackToOverage ? .waiting : .danger, policy: policy, l10n: l10n)
    case nil:
      return usage(evaluation.applicablePools, policy: policy)
    }
  }

  /// プール 1 つ分の状態（ピッカーの見出し）。温存中 → しきい値到達 → 使用率。
  static func pool(
    _ pool: HarnessQuotaPool,
    kind: HarnessAgentKind,
    policy: HarnessFallbackPolicyContext,
    l10n: LocalizationStore
  ) -> Self {
    if policy.reservedPools.contains(HarnessQuotaPoolKey(kind: kind, poolId: pool.id)) {
      return Self(text: l10n.string(.harnessUsageReservedInline), tone: .subtle)
    }
    if let recovery = HarnessQuotaThresholdRecovery(reachedIn: [pool], threshold: policy.threshold)
    {
      return reached(
        isHardLimit: pool.isExhausted, recoveryAt: recovery.recoveryAt, tone: .danger,
        policy: policy, l10n: l10n)
    }
    return usage([pool], policy: policy)
  }

  /// `上限 (2h 05m)` / `≥90% (2h 05m)`（回復時刻が不明なら括弧ごと省く）。
  private static func reached(
    isHardLimit: Bool,
    recoveryAt: Date?,
    tone: Tone,
    policy: HarnessFallbackPolicyContext,
    l10n: LocalizationStore
  ) -> Self {
    let head =
      isHardLimit
      ? l10n.string(.settingsHarnessFallbackStatusLimit) : "≥\(policy.threshold.rawValue)%"
    let reset = HarnessUsagePresentation.formatResetRemaining(
      resetsAt: recoveryAt, now: policy.now)
    return Self(text: reset.map { "\(head) (\($0))" } ?? head, tone: tone)
  }

  /// `5h 12%`（5h が無ければ `7d 28%`、未取得は空）。80% 以上または警告状態なら待ち色。
  private static func usage(
    _ pools: [HarnessQuotaPool], policy: HarnessFallbackPolicyContext
  ) -> Self {
    let shown: (HarnessQuotaPool.Slot, HarnessQuotaWindow)? =
      pools.lazy.compactMap { pool in pool.fiveHour.map { (.fiveHour, $0) } }.first
      ?? pools.lazy.compactMap { pool in pool.weekly.map { (.weekly, $0) } }.first
    guard let (slot, window) = shown else { return .empty }
    let windows = pools.flatMap { [$0.fiveHour, $0.weekly].compactMap { $0 } }
    let isWarning = windows.contains {
      HarnessUsagePresentation.quotaTone($0, threshold: policy.threshold) != .normal
    }
    return Self(
      text:
        "\(HarnessUsagePresentation.windowLabel(slot)) \(HarnessUsagePresentation.usedPercent(window))%",
      tone: isWarning ? .waiting : .subtle)
  }
}

/// ハーネス設定の 1 行（題・補足・右端の値・シェブロン）。継承中の値は淡色で描く。
struct HarnessSettingsRowContent: View {
  let title: String
  var meta: String?
  var trailingMeta: String?
  var inherited = false
  var showsChevron = true

  @Environment(\.chromeFontResolver) private var fontResolver

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      fontResolver.text(title, base: Theme.Typography.workspaceName)
        .font(Font.theme.workspaceName)
        .foregroundStyle(inherited ? Color.theme.textMuted : Color.theme.textPrimary)
        .lineLimit(1)
        .layoutPriority(1)
      if let meta, !meta.isEmpty {
        fontResolver.text(meta, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: Theme.Space.tick)
      if let trailingMeta, !trailingMeta.isEmpty {
        fontResolver.text(trailingMeta, base: Theme.Typography.meta)
          .font(Font.theme.meta)
          .foregroundStyle(Color.theme.textMuted)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      if showsChevron {
        Text("›")
          .font(Font.theme.workspaceName)
          .foregroundStyle(Color.theme.textMuted)
      }
    }
  }
}
