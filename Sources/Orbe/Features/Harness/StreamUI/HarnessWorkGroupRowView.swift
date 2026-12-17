import SwiftUI

/// 連続する作業ステップを畳んだ作業まとめ行。完了済みは枠なしの静かな 1 行、実行中は淡青地と青スピナーで示す。
/// まとめ行で第 1 段（ステップ一覧。単一ステップは詳細を直出し）、ステップ行で第 2 段（詳細）を開閉する。
struct HarnessWorkGroupRowView: View {
  let group: HarnessWorkGroup
  let isLogExpanded: (String) -> Bool
  let onToggle: (String) -> Void
  let onOpenSession: (String) -> Void

  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    let isOpen = group.isExpandable && isLogExpanded(group.id)
    VStack(alignment: .leading, spacing: 0) {
      summaryRow(isOpen: isOpen)
      if isOpen {
        if group.usesSingleStepDirectBody, let step = group.steps.first {
          HarnessStreamLogBodyView(blocks: step.log.bodyBlocks, onOpenSession: onOpenSession)
            .padding(.vertical, Theme.Layout.harnessLogBodyPadY)
            .harnessGuideRail(
              indent: Theme.Layout.harnessWorkTreeIndent,
              padLeading: Theme.Layout.harnessWorkTreePadLeading
            )
            .padding(.top, Theme.Space.tick)
            .padding(.bottom, Theme.Space.step)
        } else {
          stepTree
        }
      }
    }
    .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
    .padding(.vertical, Theme.Layout.harnessWorkGroupGapY)
  }

  // MARK: - まとめ行

  @ViewBuilder
  private func summaryRow(isOpen: Bool) -> some View {
    if group.isExpandable {
      Button {
        onToggle(group.id)
      } label: {
        summaryLabel(isOpen: isOpen)
      }
      .buttonStyle(.plain)
      .onHover { isHovered = $0 }
    } else {
      summaryLabel(isOpen: false)
    }
  }

  private func summaryLabel(isOpen: Bool) -> some View {
    let running = group.isRunning
    let padX =
      running ? Theme.Layout.harnessWorkSummaryRunningPadX : Theme.Layout.harnessWorkSummaryPadX
    let padY =
      running ? Theme.Layout.harnessWorkSummaryRunningPadY : Theme.Layout.harnessWorkSummaryPadY
    let radius =
      running
      ? Theme.Layout.harnessWorkSummaryRunningRadius : Theme.Layout.harnessWorkSummaryRadius
    return HStack(spacing: Theme.Layout.harnessLogRowGap) {
      leadingGlyph(isOpen: isOpen)
        .frame(width: Theme.Layout.harnessLogDotWidth, alignment: .center)
      Text(headline)
        .font(running ? Font.theme.harnessWorkSummaryRunning : Font.theme.harnessWorkSummary)
        .foregroundStyle(headlineColor)
        .lineLimit(1)
        .fixedSize()
      if let detail = detailText {
        Text(verbatim: "·")
          .font(Font.theme.harnessWorkDetail)
          .foregroundStyle(Color.theme.harnessTextSubtle)
        Text(detail.text)
          .font(detail.isMono ? Font.theme.harnessWorkDetailMono : Font.theme.harnessWorkDetail)
          .foregroundStyle(running ? Color.theme.textSecondary : Color.theme.harnessTextSubtle)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: 0)
      trailingAccessories(isOpen: isOpen)
    }
    .padding(.horizontal, padX)
    .padding(.vertical, padY)
    .background(summaryBackground(running: running), in: RoundedRectangle(cornerRadius: radius))
    .contentShape(Rectangle())
    .padding(summaryOutset(running: running))
  }

  /// 完了済みは左グリフを本文の左端へそろえてホバー地だけを左へはみ出させ、実行中の面は発話カードと左右端をそろえる。
  private func summaryOutset(running: Bool) -> EdgeInsets {
    guard running else {
      return EdgeInsets(
        top: 0, leading: -Theme.Layout.harnessWorkSummaryPadX, bottom: 0, trailing: 0)
    }
    let inset = Theme.Layout.harnessStreamBodyInset
    return EdgeInsets(top: 0, leading: -inset, bottom: 0, trailing: -inset)
  }

  @ViewBuilder
  private func leadingGlyph(isOpen: Bool) -> some View {
    if group.isRunning {
      StatusGlyphView(kind: .working, size: Theme.Layout.harnessLogGlyphSize)
    } else if group.isExpandable {
      MarkGlyph(
        kind: isOpen ? .chevronDown : .chevronRight,
        width: Theme.Layout.harnessLogChevronSize,
        color: Color.theme.harnessTextSubtle)
    } else {
      HarnessLogDotGlyph(
        dot: completedSingleStepDot, isExpandable: false, isExpanded: false)
    }
  }

  /// 展開できない完了済み単一ステップの状態グリフ（失敗・警告以外は控えめな完了チェック）。
  private var completedSingleStepDot: HarnessStreamLogItem.DotKind {
    switch group.steps.first?.log.dot {
    case .failure: .failure
    case .warning: .warning
    default: .done
    }
  }

  private func trailingAccessories(isOpen: Bool) -> some View {
    HStack(spacing: Theme.Layout.harnessLogRowGap) {
      if group.failedCount > 0 {
        failureBadge
      }
      if let stats = group.totalDiffStats {
        HarnessDiffStatsView(stats: stats)
      }
      if group.isRunning, group.isExpandable {
        MarkGlyph(
          kind: isOpen ? .chevronDown : .chevronRight,
          width: Theme.Layout.harnessWorkTrailingChevronSize,
          color: Color.theme.harnessTextSubtle)
      }
    }
    .fixedSize()
  }

  private var failureBadge: some View {
    HStack(spacing: Theme.Space.tick) {
      MarkGlyph(
        kind: .failure, width: Theme.Layout.harnessLogChevronSize, color: Color.theme.danger)
      Text(localization.format(.harnessWorkFailedCount, group.failedCount))
        .font(Font.theme.harnessWorkBadge)
        .foregroundStyle(Color.theme.danger)
    }
    .padding(.horizontal, Theme.Layout.harnessWorkBadgePadX)
    .padding(.vertical, Theme.Layout.harnessWorkBadgePadY)
    .background(
      Color.theme.tintRed, in: RoundedRectangle(cornerRadius: Theme.Layout.harnessWorkBadgeRadius))
  }

  private func summaryBackground(running: Bool) -> Color {
    if running { return Color.theme.harnessLiveCapBg }
    return isHovered && group.isExpandable
      ? Color.theme.surfaceInk.opacity(Theme.Opacity.harnessLogRowHover) : .clear
  }

  private var headlineColor: Color {
    if group.isRunning { return Color.theme.stateWorking }
    return isHovered && group.isExpandable ? Color.theme.textSecondary : Color.theme.textMuted
  }

  /// 見出し。通常は「作業 N ステップ」、思考だけのときは実行中「思考中」・完了「思考」／「思考 N 件」。
  private var headline: String {
    guard group.isThoughtOnly else {
      return localization.plural(
        group.workStepCount, one: .harnessWorkStepsOne, other: .harnessWorkStepsOther)
    }
    if group.isRunning { return localization.string(.harnessWorkThinking) }
    if group.workStepCount == 1 { return localization.string(.harnessWorkThought) }
    return localization.format(.harnessWorkThoughtCount, group.workStepCount)
  }

  /// 中央の要約。実行中は直近ステップ、完了済みは単一ステップの動詞と要約・思考の抜粋・内訳。
  private var detailText: (text: String, isMono: Bool)? {
    let step: HarnessWorkStep?
    if group.isThoughtOnly {
      step = group.activeSummaryStep
      let excerpt = step.map { $0.log.main.resolve(with: localization) } ?? ""
      return excerpt.isEmpty ? nil : (excerpt, false)
    }
    if group.isRunning {
      step = group.activeSummaryStep
    } else if let single = group.singlePrimaryStep {
      step = single
    } else {
      let breakdown = group.breakdown.map {
        "\($0.category.label.resolve(with: localization)) \($0.count)"
      }
      return (breakdown.joined(separator: " · "), false)
    }
    guard let step else { return nil }
    let verb = step.category.label.resolve(with: localization)
    let main = step.log.main.resolve(with: localization)
    let text = main.isEmpty ? verb : "\(verb) · \(main)"
    return (text, !step.category.usesProseVerb)
  }

  // MARK: - ステップツリー

  private var stepTree: some View {
    VStack(alignment: .leading, spacing: Theme.Space.hair) {
      ForEach(group.steps) { step in
        HarnessWorkStepRowView(
          step: step,
          isExpanded: step.log.isExpandable && isLogExpanded(step.id),
          onToggle: { onToggle(step.id) },
          onOpenSession: onOpenSession)
      }
    }
    .harnessGuideRail(
      indent: Theme.Layout.harnessWorkTreeIndent,
      padLeading: Theme.Layout.harnessWorkTreePadLeading
    )
    .padding(.top, Theme.Space.tick)
    .padding(.bottom, Theme.Space.step)
  }
}

/// ステップツリーの 1 行と、その第 2 段（詳細ボディ）。
private struct HarnessWorkStepRowView: View {
  let step: HarnessWorkStep
  let isExpanded: Bool
  let onToggle: () -> Void
  let onOpenSession: (String) -> Void

  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if step.log.isExpandable {
        Button(action: onToggle) { rowLabel }
          .buttonStyle(.plain)
          .onHover { isHovered = $0 }
      } else {
        rowLabel
      }
      if isExpanded {
        HarnessStreamLogBodyView(blocks: step.log.bodyBlocks, onOpenSession: onOpenSession)
          .padding(.vertical, Theme.Layout.harnessLogBodyPadY)
          .harnessGuideRail(
            indent: Theme.Layout.harnessWorkStepDetailIndent,
            padLeading: Theme.Layout.harnessLogBodyPadLeading
          )
          .padding(.top, Theme.Space.tick)
          .padding(.bottom, Theme.Space.step)
      }
    }
  }

  private var rowLabel: some View {
    let usesProse = step.category.usesProseVerb
    return HStack(spacing: Theme.Layout.harnessLogRowGap) {
      HarnessLogDotGlyph(
        dot: step.log.dot, isExpandable: step.log.isExpandable, isExpanded: isExpanded)
      Text(step.log.verb.resolve(with: localization))
        .font(usesProse ? Font.theme.harnessWorkDetail : Font.theme.harnessWorkDetailMono)
        .foregroundStyle(verbColor(usesProse: usesProse))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .frame(minWidth: Theme.Layout.harnessWorkStepVerbWidth, alignment: .leading)
      Text(step.log.main.resolve(with: localization))
        .font(
          step.category == .thought
            ? Font.theme.harnessWorkDetail : Font.theme.harnessWorkDetailMono
        )
        .foregroundStyle(
          isHovered && step.log.isExpandable ? Color.theme.textSecondary : Color.theme.textMuted
        )
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 0)
      if let stats = step.log.diffStats {
        HarnessDiffStatsView(stats: stats)
      }
      if let note = step.log.note {
        Text(note.resolve(with: localization))
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .lineLimit(1)
          .fixedSize()
      }
    }
    .padding(.horizontal, Theme.Layout.harnessLogRowPadX)
    .padding(.vertical, Theme.Layout.harnessLogRowPadY)
    .background(
      isHovered && step.log.isExpandable
        ? Color.theme.surfaceInk.opacity(Theme.Opacity.harnessLogRowHover) : .clear,
      in: RoundedRectangle(cornerRadius: Theme.Layout.harnessLogRowRadius)
    )
    .contentShape(Rectangle())
    .padding(.leading, -Theme.Layout.harnessLogRowPadX)
  }

  private func verbColor(usesProse: Bool) -> Color {
    switch step.log.dot {
    case .failure: Color.theme.danger
    case .warning: Color.theme.conflict
    case .working: Color.theme.stateWorking
    default: usesProse ? Color.theme.textMuted : Color.theme.textSecondary
    }
  }
}
