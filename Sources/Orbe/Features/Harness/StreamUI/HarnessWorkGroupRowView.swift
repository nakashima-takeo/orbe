import SwiftUI

struct HarnessWorkGroupRowView: View {
  let group: HarnessWorkGroup
  let fileLinks: HarnessFileLinkContext
  let isLogExpanded: (String) -> Bool
  let onToggle: (String) -> Void
  let onOpenSession: (String) -> Void

  @Environment(\.localization) private var localization
  @Environment(\.harnessTextMetrics) private var textMetrics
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
            content: step.log.body, fileLinks: fileLinks, onOpenSession: onOpenSession
          )
          .harnessSearchPart(.step(step.id))
          .harnessExpandedFocusScope(group.id)
          .padding(.vertical, Theme.Layout.harnessLogBodyPadY)
          .harnessGuideRail(
            indent: textMetrics.length(Theme.Layout.harnessWorkTreeIndent),
            padLeading: textMetrics.length(Theme.Layout.harnessWorkTreePadLeading)
          )
          .padding(.top, Theme.Space.tick)
          .padding(.bottom, Theme.Space.step)
        } else {
          stepTree
            .harnessExpandedFocusScope(group.id)
        }
      }
    }
    .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
  }

  private func summaryRow(isOpen: Bool, openRequest: HarnessFileOpenRequest?) -> some View {
    HStack(spacing: 0) {
      if group.isExpandable {
        Button {
          onToggle(group.id)
        } label: {
          summaryLabel(isOpen: isOpen, isClickable: true)
        }
        .buttonStyle(.plain)
        .accessibilityHint(expansionHint(isOpen: isOpen))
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
      HarnessSearchableText(string: group.headline(localization))
        .harnessSearchPart(.headline)
        .font(textMetrics.font(Theme.Typography.harnessWorkSummary))
        .foregroundStyle(
          isHovered && isClickable ? Color.theme.textSecondary : Color.theme.textMuted
        )
        .lineLimit(1)
        .fixedSize()
      if let detail = group.summary(localization) {
        Text(verbatim: "·")
          .font(textMetrics.font(Theme.Typography.harnessWorkDetail))
          .foregroundStyle(Color.theme.harnessTextSubtle)
        HarnessSearchableText(string: detail.text)
          .harnessSearchPart(.summary)
          .font(
            detail.isMono
              ? textMetrics.font(Theme.Typography.harnessWorkDetailMono)
              : textMetrics.font(Theme.Typography.harnessWorkDetail)
          )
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
    let glyph = HarnessLogDotGlyph(
      dot: leadingDot, isExpandable: group.isExpandable, isExpanded: isOpen)
    if let warningNote {
      glyph
        .accessibilityElement()
        .accessibilityLabel(warningNote)
    } else {
      glyph
    }
  }

  private var leadingDot: HarnessStreamLogItem.DotKind {
    switch group.singlePrimaryStep?.log.dot {
    case .warning: .warning
    case .failure where !group.isExpandable: .failure
    default: group.isExpandable ? .chevron : .done
    }
  }

  private var warningNote: String? {
    guard leadingDot == .warning else { return nil }
    return group.singlePrimaryStep?.log.note?.resolve(with: localization)
  }

  private func expansionHint(isOpen: Bool) -> String {
    guard leadingDot == .warning else { return "" }
    return localization.string(isOpen ? .harnessWorkCollapseHint : .harnessWorkExpandHint)
  }

  private var failureBadge: some View {
    HStack(spacing: Theme.Space.tick) {
      MarkGlyph(
        kind: .failure, width: textMetrics.length(Theme.Layout.harnessLogChevronSize),
        color: Color.theme.danger)
      Text(localization.format(.harnessWorkFailedCount, group.failedCount))
        .font(textMetrics.font(Theme.Typography.harnessWorkBadge))
        .foregroundStyle(Color.theme.danger)
    }
    .padding(.horizontal, textMetrics.length(Theme.Layout.harnessWorkBadgePadX))
    .padding(.vertical, textMetrics.length(Theme.Layout.harnessWorkBadgePadY))
    .background(
      Color.theme.tintRed,
      in: RoundedRectangle(cornerRadius: textMetrics.length(Theme.Layout.harnessWorkBadgeRadius)))
  }

  private var stepTree: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(group.steps) { step in
        HarnessWorkStepRowView(
          step: step,
          isExpanded: step.log.isExpandable && isLogExpanded(step.id),
          fileLinks: fileLinks,
          onToggle: { onToggle(step.id) },
          onOpenSession: onOpenSession
        )
        .harnessSearchPart(.step(step.id))
      }
    }
    .harnessGuideRail(
      indent: textMetrics.length(Theme.Layout.harnessWorkTreeIndent),
      padLeading: textMetrics.length(Theme.Layout.harnessWorkTreePadLeading)
    )
    .padding(.top, Theme.Space.tick)
    .padding(.bottom, Theme.Space.step)
  }
}

private struct HarnessWorkStepRowView: View {
  let step: HarnessWorkStep
  let isExpanded: Bool
  let fileLinks: HarnessFileLinkContext
  let onToggle: () -> Void
  let onOpenSession: (String) -> Void

  @Environment(\.localization) private var localization
  @Environment(\.harnessTextMetrics) private var textMetrics
  @State private var isHovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HarnessFilePresenceView(reference: step.log.fileReference, links: fileLinks) {
        headerRow(openRequest: $0)
      }
      if isExpanded {
        HarnessStreamLogBodyView(
          content: step.log.body, fileLinks: fileLinks, onOpenSession: onOpenSession
        )
        .harnessExpandedFocusScope(step.id)
        .padding(.vertical, Theme.Layout.harnessLogBodyPadY)
        .harnessGuideRail(
          indent: textMetrics.length(Theme.Layout.harnessWorkStepDetailIndent),
          padLeading: textMetrics.length(Theme.Layout.harnessLogBodyPadLeading)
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
      HarnessSearchableText(string: step.log.verb.resolve(with: localization))
        .harnessSearchPart(.verb)
        .font(
          verbUsesProse
            ? textMetrics.font(Theme.Typography.harnessWorkDetail)
            : textMetrics.font(Theme.Typography.harnessWorkDetailMono)
        )
        .foregroundStyle(verbColor(usesProse: verbUsesProse))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .frame(
          minWidth: textMetrics.length(Theme.Layout.harnessWorkStepVerbWidth), alignment: .leading)
      HarnessSearchableText(string: step.log.main.resolve(with: localization))
        .harnessSearchPart(.main)
        .font(
          step.category.usesProseMain
            ? textMetrics.font(Theme.Typography.harnessWorkDetail)
            : textMetrics.font(Theme.Typography.harnessWorkDetailMono)
        )
        .foregroundStyle(isHighlighted ? Color.theme.textSecondary : Color.theme.textMuted)
        .lineLimit(1)
        .truncationMode(.tail)
        .layoutPriority(step.log.modelPair == nil ? 0 : 1)
      if let pair = step.log.modelPair {
        HarnessSearchableText(string: pair.shortDisplayLabel)
          .harnessSearchPart(.model)
          .font(textMetrics.font(Theme.Typography.harnessMeta))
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
          .harnessSearchPart(.note)
          .font(textMetrics.font(Theme.Typography.harnessMeta))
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
