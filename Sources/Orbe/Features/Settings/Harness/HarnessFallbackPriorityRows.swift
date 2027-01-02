import SwiftUI

enum HarnessFallbackPriorityRows {
  enum RowKind: Equatable {
    case info
    case candidate(Int)
    case add
  }

  struct Input {
    let chain: [HarnessFallbackCandidate]
    let policy: HarnessFallbackPolicyContext
    let savedEffort: (HarnessFallbackCandidate) -> String?
    let l10n: LocalizationStore
    let onEditNote: (Int) -> Void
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
    if input.chain.isEmpty {
      result.append(.info, infoRow(title: l10n.string(.settingsHarnessFallbackUnset)))
    } else {
      let resolution = HarnessFallbackEvaluator.resolve(chain: input.chain, policy: input.policy)
      for (index, candidate) in input.chain.enumerated() {
        result.append(
          .candidate(index),
          candidateRow(
            index: index, candidate: candidate,
            evaluation: resolution.evaluations[index],
            isSelected: resolution.selectedIndex == index, input: input))
      }
    }
    result.append(.add, addRow(title: l10n.string(.settingsHarnessFallbackAdd)))
    return result
  }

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
      number: index + 1, candidate: candidate, effort: input.savedEffort(candidate),
      isLive: isSelected, isUsable: evaluation.isLaunchable, status: status)
    let actions = HarnessPriorityRowActions(
      canMoveUp: index > 0, canMoveDown: index < input.chain.count - 1, l10n: input.l10n,
      onEditNote: { input.onEditNote(index) },
      onMoveUp: { input.onMove(index, -1) },
      onMoveDown: { input.onMove(index, 1) },
      onRemove: { input.onRemove(index) })
    return PaletteModel.RowItem(
      label: "\(candidate.model) (\(candidate.kind.rawValue))",
      customContent: AnyView(content),
      stableId: "\(candidate.kind.rawValue):\(candidate.model)",
      trailingHoverActions: AnyView(actions))
  }

  private static func infoRow(title: String) -> PaletteModel.RowItem {
    let content = HarnessSettingsRowContent(title: title, inherited: true)
    return PaletteModel.RowItem(
      label: title, enabled: false, inherited: true, customContent: AnyView(content))
  }

  private static func addRow(title: String) -> PaletteModel.RowItem {
    PaletteModel.RowItem(
      label: title, customContent: AnyView(HarnessPriorityAddRowView(title: title)))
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

struct HarnessPriorityRowView: View {
  let number: Int
  let candidate: HarnessFallbackCandidate
  var effort: String?
  let isLive: Bool
  let isUsable: Bool
  let status: HarnessFallbackStatusText

  @Environment(\.paletteRowHovered) private var isHovered

  var body: some View {
    HStack(alignment: .top, spacing: Theme.Space.step) {
      lead
      VStack(alignment: .leading, spacing: Theme.Space.hair) {
        modelLine
        if let note = candidate.note {
          Text(verbatim: note)
            .font(Font.theme.bodySmall)
            .foregroundStyle(Color.theme.textMuted)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.bottom, Theme.Space.hair)
        }
      }
    }
  }

  private var lead: some View {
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
    .frame(minHeight: Theme.Layout.harnessPriorityActionSize)
  }

  private var modelLine: some View {
    HStack(spacing: Theme.Space.step) {
      HarnessModelPairView(
        parts: HarnessModelPairParts.modelPair(
          kind: candidate.kind, model: candidate.model, effort: effort),
        font: Theme.Typography.harnessPopoverRowMono,
        modelColor: isUsable ? Color.theme.textSecondary : Color.theme.harnessTextSubtle,
        cliColor: Color.theme.harnessTextSubtle)
      Spacer(minLength: Theme.Space.tick)
      if isHovered {
        Color.clear.frame(width: HarnessPriorityRowActions.width, height: 0)
      } else if !status.text.isEmpty {
        Text(verbatim: status.text)
          .font(Font(Theme.Typography.harnessPriorityMetric as CTFont))
          .foregroundStyle(status.tone.color)
          .lineLimit(1)
      }
    }
    .frame(minHeight: Theme.Layout.harnessPriorityActionSize)
  }
}

struct HarnessPriorityRowActions: View {
  let canMoveUp: Bool
  let canMoveDown: Bool
  let l10n: LocalizationStore
  let onEditNote: () -> Void
  let onMoveUp: () -> Void
  let onMoveDown: () -> Void
  let onRemove: () -> Void

  static let width =
    Theme.Layout.harnessPriorityActionSize * 4 + Theme.Layout.harnessPriorityActionGap * 3

  var body: some View {
    HStack(spacing: Theme.Layout.harnessPriorityActionGap) {
      HarnessPriorityIconButton(
        glyph: .pencil, isEnabled: true, isDestructive: false,
        help: l10n.string(.settingsHarnessFallbackEditNote), action: onEditNote)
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

struct HarnessPriorityAddRowView: View {
  let title: String

  var body: some View {
    HStack(spacing: Theme.Space.step) {
      MarkGlyph(kind: .plus, width: 11, color: Color.theme.textMuted)
        .frame(width: Theme.Layout.harnessPriorityLeadWidth, alignment: .trailing)
      Text(title)
        .font(Font.theme.workspaceName)
        .foregroundStyle(Color.theme.textMuted)
        .lineLimit(1)
      Spacer(minLength: 0)
    }
  }
}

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
    case .manualRetryRequired:
      return reached(
        isHardLimit: evaluation.isHardExhausted, recoveryAt: nil,
        tone: .danger, policy: policy, l10n: l10n)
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
