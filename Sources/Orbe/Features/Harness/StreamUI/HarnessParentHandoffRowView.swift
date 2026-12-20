import SwiftUI

/// 別 CLI へのセッション内ハンドオフ（親・子共通）の境界。左右 1px の水平線の中央に
/// `<旧モデル (CLI)> → <新モデル (CLI)>` と自動引き継ぎの契機ラベルを置き、クリック（または `⌃O`）で
/// 引き継ぎ要約（自動引き継ぎの理由・直近ターン数・変更ファイル・続きを開ける子セッション・除外した MCP サーバー）を開く。
struct HarnessParentHandoffRowView: View {
  let item: HarnessParentHandoffItem
  let isExpanded: Bool
  let onToggle: () -> Void
  let onOpenSession: (String) -> Void

  @Environment(\.localization) private var l10n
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
    HStack(spacing: Theme.Space.step) {
      rule
      Button(action: onToggle) {
        HStack(spacing: Theme.Space.note) {
          HarnessModelPairView(
            parts: item.fromPair, font: Theme.Typography.harnessHandoffLabel,
            modelColor: Color.theme.harnessTextSubtle, cliColor: Color.theme.harnessTextSubtle)
          MarkGlyph(
            kind: .arrowRight, width: Theme.Layout.harnessHandoffArrowSize,
            color: Color.theme.harnessTextSubtle
          )
          .fixedSize()
          HarnessModelPairView(
            parts: item.toPair, font: Theme.Typography.harnessHandoffLabel,
            modelColor: Color.theme.textSecondary, cliColor: Color.theme.harnessTextSubtle)
          if let reason = item.reason {
            Text(l10n.string(reason.labelKey))
              .font(Font.theme.harnessHandoffLabel)
              .foregroundStyle(Color.theme.harnessTextSubtle)
          }
          if !item.excludedMCPServers.isEmpty {
            Text(
              l10n.plural(
                item.excludedMCPServers.count, one: .harnessLogNoteMCPExcludedOne,
                other: .harnessLogNoteMCPExcludedOther)
            )
            .font(Font.theme.harnessHandoffLabel)
            .foregroundStyle(Color.theme.harnessTextSubtle)
          }
          MarkGlyph(
            kind: isExpanded ? .chevronDown : .chevronRight,
            width: Theme.Layout.harnessHandoffChevronSize, color: Color.theme.harnessTextSubtle
          )
          .fixedSize()
        }
        .lineLimit(1)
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
    .font(Font.theme.harnessHandoffDetail)
    .foregroundStyle(Color.theme.textSecondary)
    .textSelection(.enabled)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, Theme.Layout.harnessHandoffDetailPadX)
    .padding(.vertical, Theme.Layout.harnessHandoffDetailPadY)
    .overlay(alignment: .leading) {
      Rectangle().fill(Color.theme.harnessLogGuide).frame(width: Theme.Stroke.hairline)
    }
    .padding(.leading, Theme.Layout.harnessHandoffDetailIndent)
    .padding(.top, Theme.Space.note)
  }

  private func changedFileLine(_ file: HarnessHandoffChangedFile) -> some View {
    HStack(spacing: Theme.Space.step) {
      Text(file.path)
        .font(Font.theme.harnessHandoffLabel)
        .lineLimit(1)
        .truncationMode(.middle)
      if let added = file.addedLines {
        Text("+\(added)").foregroundStyle(Color.theme.success)
      }
      if let removed = file.removedLines {
        Text("−\(removed)").foregroundStyle(Color.theme.danger)
      }
    }
    .font(Font.theme.harnessHandoffLabel)
  }

  @ViewBuilder
  private func childLine(_ child: HarnessParentHandoffChildItem) -> some View {
    let label = HStack(spacing: Theme.Space.step) {
      Text(child.id).font(Font.theme.harnessHandoffLabel)
      if let role = child.role {
        Text(role)
      }
      HarnessModelPairView(
        parts: child.modelPair, font: Theme.Typography.harnessHandoffLabel,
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
