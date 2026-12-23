import SwiftUI

/// 連続する完了済み作業ステップを畳んだ静かな 1 行作業まとめ行。
/// まとめ行で第 1 段（ステップ一覧。モデル名・子セッション遷移口の無い単一ステップは詳細を直出し）、ステップ行で第 2 段（詳細）を開閉する。
struct HarnessWorkGroupRowView: View {
  let group: HarnessWorkGroup
  let fileLinks: HarnessFileLinkContext
  let isLogExpanded: (String) -> Bool
  let onToggle: (String) -> Void
  let onOpenSession: (String) -> Void

  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    let isOpen = group.isExpandable && isLogExpanded(group.id)
    VStack(alignment: .leading, spacing: 0) {
      HarnessFilePresenceView(reference: group.singleStepFileReference, links: fileLinks) {
        summaryRow(isOpen: isOpen, openRequest: $0)
      }
      if isOpen {
        if group.usesSingleStepDirectBody, let step = group.steps.first {
          HarnessStreamLogBodyView(
            blocks: step.log.bodyBlocks, fileLinks: fileLinks, onOpenSession: onOpenSession
          )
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

  /// 展開できる行のクリックは開閉、展開できない行のクリックはファイルを開く。
  private func summaryRow(isOpen: Bool, openRequest: HarnessFileOpenRequest?) -> some View {
    HStack(spacing: 0) {
      if group.isExpandable {
        Button {
          onToggle(group.id)
        } label: {
          summaryLabel(isOpen: isOpen, isClickable: true)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
      } else if let openRequest {
        HarnessFileOpenRowButton(request: openRequest, links: fileLinks) {
          summaryLabel(isOpen: false, isClickable: true)
        }
        .onHover { isHovered = $0 }
      } else {
        summaryLabel(isOpen: false, isClickable: false)
      }
      if let openRequest {
        HarnessFileOpenButton(
          request: openRequest, links: fileLinks, duplicatesRow: !group.isExpandable)
      }
    }
  }

  private func summaryLabel(isOpen: Bool, isClickable: Bool) -> some View {
    HStack(spacing: Theme.Space.note) {
      leadingGlyph(isOpen: isOpen)
        .frame(width: Theme.Layout.harnessLogDotWidth, alignment: .center)
      Text(headline)
        .font(Font.theme.harnessWorkSummary)
        .foregroundStyle(
          isHovered && isClickable ? Color.theme.textSecondary : Color.theme.textMuted
        )
        .lineLimit(1)
        .fixedSize()
      if let detail = detailText {
        Text(verbatim: "·")
          .font(Font.theme.harnessWorkDetail)
          .foregroundStyle(Color.theme.harnessTextSubtle)
        Text(detail.text)
          .font(detail.isMono ? Font.theme.harnessWorkDetailMono : Font.theme.harnessWorkDetail)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      if group.failedCount > 0 {
        failureBadge
          .fixedSize()
      }
      if let stats = group.totalDiffStats {
        HarnessDiffStatsView(stats: stats)
          .fixedSize()
      }
    }
    .padding(.horizontal, Theme.Layout.harnessWorkSummaryPadX)
    .padding(.vertical, Theme.Layout.harnessWorkSummaryPadY)
    .background(
      isHovered && isClickable
        ? Color.theme.surfaceInk.opacity(Theme.Opacity.harnessLogRowHover) : .clear,
      in: RoundedRectangle(cornerRadius: Theme.Layout.harnessWorkSummaryRadius)
    )
    .contentShape(Rectangle())
    .padding(.leading, -Theme.Layout.harnessWorkSummaryPadX)
  }

  @ViewBuilder
  private func leadingGlyph(isOpen: Bool) -> some View {
    if group.isExpandable {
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

  /// 見出し。通常は「N 件の作業」、思考だけのときは「思考」／「思考 N 件」。
  private var headline: String {
    guard group.isThoughtOnly else {
      return localization.plural(
        group.workStepCount, one: .harnessWorkStepsOne, other: .harnessWorkStepsOther)
    }
    if group.workStepCount == 1 { return localization.string(.harnessWorkThought) }
    return localization.format(.harnessWorkThoughtCount, group.workStepCount)
  }

  /// 見出しに添える要約（思考抜粋・単一ステップ要約・複数ステップの委譲ロール併記・カテゴリ内訳）。
  private var detailText: (text: String, isMono: Bool)? {
    if group.isThoughtOnly {
      let excerpt = group.activeSummaryStep.map { $0.log.main.resolve(with: localization) } ?? ""
      return excerpt.isEmpty ? nil : (excerpt, false)
    }
    if let single = group.singlePrimaryStep {
      let verb = single.category.label.resolve(with: localization)
      let main = single.log.main.resolve(with: localization)
      let text = main.isEmpty ? verb : "\(verb) · \(main)"
      return (text, !single.category.usesProseLabel)
    }
    if !group.delegatedRoles.isEmpty {
      return (group.delegatedRoles.joined(separator: ", "), false)
    }
    let breakdown = group.breakdown.map {
      "\($0.category.label.resolve(with: localization)) \($0.count)"
    }
    return breakdown.isEmpty ? nil : (breakdown.joined(separator: " · "), false)
  }

  // MARK: - ステップツリー

  private var stepTree: some View {
    VStack(alignment: .leading, spacing: Theme.Space.hair) {
      ForEach(group.steps) { step in
        HarnessWorkStepRowView(
          step: step,
          isExpanded: step.log.isExpandable && isLogExpanded(step.id),
          fileLinks: fileLinks,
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

/// ステップツリーの 1 行と、その第 2 段（詳細ボディ）。行クリック（詳細開閉）と `開く ›`（子遷移・ファイルを開く）を
/// 分離する。展開できない行のクリックは、実在するファイルを開く。
private struct HarnessWorkStepRowView: View {
  let step: HarnessWorkStep
  let isExpanded: Bool
  let fileLinks: HarnessFileLinkContext
  let onToggle: () -> Void
  let onOpenSession: (String) -> Void

  @Environment(\.localization) private var localization
  @State private var isHovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HarnessFilePresenceView(reference: step.log.fileReference, links: fileLinks) {
        headerRow(openRequest: $0)
      }
      if isExpanded {
        HarnessStreamLogBodyView(
          blocks: step.log.bodyBlocks, fileLinks: fileLinks, onOpenSession: onOpenSession
        )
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

  private func headerRow(openRequest: HarnessFileOpenRequest?) -> some View {
    let isHighlighted = isHovered && (step.log.isExpandable || openRequest != nil)
    return HStack(spacing: Theme.Layout.harnessLogRowGap) {
      if step.log.isExpandable {
        Button(action: onToggle) { rowContent(isHighlighted: isHighlighted) }
          .buttonStyle(.plain)
      } else if let openRequest {
        HarnessFileOpenRowButton(request: openRequest, links: fileLinks) {
          rowContent(isHighlighted: isHighlighted)
        }
      } else {
        rowContent(isHighlighted: isHighlighted)
      }
      if let openId = step.log.openSessionId {
        HarnessLogOpenButton { onOpenSession(openId) }
      } else if let openRequest {
        HarnessFileOpenButton(
          request: openRequest, links: fileLinks, duplicatesRow: !step.log.isExpandable)
      }
    }
    .padding(.horizontal, Theme.Layout.harnessLogRowPadX)
    .padding(.vertical, Theme.Layout.harnessLogRowPadY)
    .background(
      isHighlighted
        ? Color.theme.surfaceInk.opacity(Theme.Opacity.harnessLogRowHover) : .clear,
      in: RoundedRectangle(cornerRadius: Theme.Layout.harnessLogRowRadius)
    )
    .padding(.leading, -Theme.Layout.harnessLogRowPadX)
    .onHover { isHovered = $0 }
  }

  private func rowContent(isHighlighted: Bool) -> some View {
    let verbUsesProse = step.category.usesProseVerb
    return HStack(spacing: Theme.Layout.harnessLogRowGap) {
      HarnessLogDotGlyph(
        dot: step.log.dot, isExpandable: step.log.isExpandable, isExpanded: isExpanded)
      Text(step.log.verb.resolve(with: localization))
        .font(verbUsesProse ? Font.theme.harnessWorkDetail : Font.theme.harnessWorkDetailMono)
        .foregroundStyle(verbColor(usesProse: verbUsesProse))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .frame(minWidth: Theme.Layout.harnessWorkStepVerbWidth, alignment: .leading)
      Text(step.log.main.resolve(with: localization))
        .font(
          step.category.usesProseMain
            ? Font.theme.harnessWorkDetail : Font.theme.harnessWorkDetailMono
        )
        .foregroundStyle(isHighlighted ? Color.theme.textSecondary : Color.theme.textMuted)
        .lineLimit(1)
        .truncationMode(.tail)
        .layoutPriority(step.log.modelPair == nil ? 0 : 1)
      if let pair = step.log.modelPair {
        Text(verbatim: pair.shortDisplayLabel)
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      Spacer(minLength: 0)
      if let stats = step.log.diffStats {
        HarnessDiffStatsView(stats: stats)
      }
      if let note = step.log.note {
        HarnessDisplayTextView(text: note)
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }
    .contentShape(Rectangle())
  }

  private func verbColor(usesProse: Bool) -> Color {
    switch step.log.dot {
    case .failure: Color.theme.danger
    case .warning: Color.theme.conflict
    default: usesProse ? Color.theme.harnessTextSubtle : Color.theme.textSecondary
    }
  }
}
