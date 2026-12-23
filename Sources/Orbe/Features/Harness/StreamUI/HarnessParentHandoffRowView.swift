import SwiftUI

/// 別 CLI へのセッション内ハンドオフ（親・子共通）の境界。左右 1px の水平線の中央に
/// `<旧モデル> → <新モデル>`（除外 MCP があれば件数注記を併記）を置き、クリック（または `⌃O`）で引き継ぎ要約
/// （自動引き継ぎの理由・直近ターン数・変更ファイル・続きを開ける子セッション・除外した MCP サーバー）を開く。
struct HarnessParentHandoffRowView: View {
  let item: HarnessParentHandoffItem
  let isExpanded: Bool
  let onToggle: () -> Void
  let onOpenSession: (String) -> Void

  @Environment(\.localization) private var l10n
  @Environment(\.harnessTextMetrics) private var textMetrics
  @State private var isHovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      divider
      if isExpanded {
        detail
      }
    }
    .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
    .padding(.vertical, Theme.Layout.harnessHandoffGap)
  }

  private var divider: some View {
    let labels = pillLabels
    return HStack(spacing: Theme.Space.step) {
      rule
      Button(action: onToggle) {
        HStack(spacing: Theme.Space.note) {
          Text(verbatim: labels.from)
            .font(textMetrics.font(Theme.Typography.harnessHandoffLabel))
            .foregroundStyle(Color.theme.harnessTextSubtle)
            .lineLimit(1)
            .truncationMode(.tail)
          MarkGlyph(
            kind: .arrowRight, width: textMetrics.length(Theme.Layout.harnessHandoffArrowSize),
            color: Color.theme.harnessTextSubtle
          )
          .fixedSize()
          Text(verbatim: labels.to)
            .font(textMetrics.font(Theme.Typography.harnessHandoffLabel))
            .foregroundStyle(Color.theme.textSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
          if !item.excludedMCPServers.isEmpty {
            Text(
              l10n.plural(
                item.excludedMCPServers.count, one: .harnessLogNoteMCPExcludedOne,
                other: .harnessLogNoteMCPExcludedOther)
            )
            .font(textMetrics.font(Theme.Typography.harnessHandoffLabel))
            .foregroundStyle(Color.theme.harnessTextSubtle)
            .lineLimit(1)
            .truncationMode(.tail)
          }
          MarkGlyph(
            kind: isExpanded ? .chevronDown : .chevronRight,
            width: textMetrics.length(Theme.Layout.harnessHandoffChevronSize),
            color: Color.theme.harnessTextSubtle
          )
          .fixedSize()
        }
        .padding(.horizontal, Theme.Layout.harnessHandoffLabelPadX)
        .padding(.vertical, Theme.Layout.harnessHandoffLabelPadY)
        .background(
          Capsule().fill(
            Color.theme.surfaceInk.opacity(isHovered ? Theme.Opacity.harnessUsageFooterHover : 0))
        )
        .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .help(l10n.string(.harnessHandoffToggleHelp))
      .onHover { isHovered = $0 }
      .layoutPriority(1)
      rule
    }
  }

  /// ピル表記。通常は短いモデル名同士（未設定は CLI 名）、別 CLI で短縮表記が一致するときのみ CLI を併記する。
  private var pillLabels: (from: String, to: String) {
    Self.pillLabels(from: item.fromPair, to: item.toPair)
  }

  static func pillLabels(
    from: HarnessModelPairParts, to: HarnessModelPairParts
  ) -> (from: String, to: String) {
    let fromShort = from.shortDisplayLabel
    let toShort = to.shortDisplayLabel
    if fromShort == toShort, from.cli != to.cli {
      return (from.plainText, to.plainText)
    }
    return (fromShort, toShort)
  }

  private var rule: some View {
    Rectangle()
      .fill(Color.theme.surface1)
      .frame(height: Theme.Stroke.hairline)
      .frame(minWidth: Theme.Space.bar)
  }

  private var detail: some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      if let reason = item.reason {
        HarnessDisplayTextView(text: .handoffReason(reason))
      }
      if item.recentTurnCount > 0 {
        Text(l10n.format(.harnessHandoffSummaryRecentTurns, item.recentTurnCount))
      }
      if item.totalChangedFileCount > 0 {
        Text(l10n.format(.harnessHandoffSummaryChangedFiles, item.totalChangedFileCount))
          .padding(.top, Theme.Space.hair)
        ForEach(Array(item.changedFiles.enumerated()), id: \.offset) { _, file in
          changedFileLine(file)
        }
        moreLine(item.totalChangedFileCount - item.changedFiles.count)
      }
      if item.totalResumableChildCount > 0 {
        Text(l10n.format(.harnessHandoffSummaryChildren, item.totalResumableChildCount))
          .padding(.top, Theme.Space.hair)
        ForEach(item.resumableChildren) { child in
          childLine(child)
        }
        moreLine(item.totalResumableChildCount - item.resumableChildren.count)
      }
      ForEach(Array(item.excludedMCPServers.enumerated()), id: \.offset) { _, excluded in
        Text(
          l10n.format(
            HarnessStreamEntryMapper.mcpExclusionKey(excluded.reason), excluded.name))
      }
    }
    .font(textMetrics.font(Theme.Typography.harnessHandoffDetail))
    .foregroundStyle(Color.theme.textMuted)
    .textSelection(.enabled)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Theme.Layout.harnessHandoffDetailPadX)
    .padding(.vertical, Theme.Layout.harnessHandoffDetailPadY)
    .overlay(alignment: .leading) {
      Rectangle().fill(Color.theme.harnessLogGuide).frame(width: Theme.Stroke.hairline)
    }
    .padding(.leading, textMetrics.length(Theme.Layout.harnessHandoffDetailIndent))
    .padding(.top, Theme.Space.note)
  }

  private func changedFileLine(_ file: HarnessHandoffChangedFile) -> some View {
    let added = file.addedLines ?? 0
    let removed = file.removedLines ?? 0
    return HStack(spacing: Theme.Space.step) {
      Text(file.path)
        .font(textMetrics.font(Theme.Typography.harnessHandoffLabel))
        .lineLimit(1)
        .truncationMode(.middle)
      if added > 0 || removed > 0 {
        HarnessDiffStatsView(stats: HarnessDiffStats(added: added, removed: removed))
      }
    }
  }

  @ViewBuilder
  private func childLine(_ child: HarnessParentHandoffChildItem) -> some View {
    let label = HStack(spacing: Theme.Space.step) {
      Text(child.id).font(textMetrics.font(Theme.Typography.harnessHandoffLabel))
      if let role = child.role {
        Text(role)
      }
      HarnessModelPairView(
        parts: child.modelPair, font: textMetrics.nsFont(Theme.Typography.harnessHandoffLabel),
        modelColor: Color.theme.harnessTextSubtle, cliColor: Color.theme.harnessTextSubtle)
    }
    .lineLimit(1)
    if child.canOpen {
      Button {
        onOpenSession(child.id)
      } label: {
        label.foregroundStyle(Color.theme.accentBright)
      }
      .buttonStyle(.plain)
    } else {
      label
    }
  }

  @ViewBuilder
  private func moreLine(_ count: Int) -> some View {
    if count > 0 {
      Text(l10n.format(.harnessHandoffSummaryMore, count))
        .foregroundStyle(Color.theme.harnessTextSubtle)
    }
  }
}
