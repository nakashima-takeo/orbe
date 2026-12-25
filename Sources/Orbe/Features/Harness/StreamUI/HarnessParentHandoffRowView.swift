import SwiftUI

/// 別 CLI へのセッション内ハンドオフ（親・子共通）の境界。左右 1px の水平線の中央に
/// `<旧モデル> → <新モデル>`（除外 MCP があれば件数注記を併記）を置き、クリック（または `⌃O`）で引き継ぎ要約
/// （自動引き継ぎの理由・直近ターン数・変更ファイル・続きを開ける子セッション・除外した MCP サーバー）を開く。
struct HarnessParentHandoffRowView: View {
  let item: HarnessParentHandoffItem
  let isExpanded: Bool
  let fileLinks: HarnessFileLinkContext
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
    let labels = item.dividerLabels
    return HStack(spacing: Theme.Space.step) {
      rule
      Button(action: onToggle) {
        HStack(spacing: Theme.Space.note) {
          HarnessSearchableText(string: labels.from)
            .harnessSearchPart(.from)
            .font(textMetrics.font(Theme.Typography.harnessHandoffLabel))
            .foregroundStyle(Color.theme.harnessTextSubtle)
            .lineLimit(1)
            .truncationMode(.tail)
          MarkGlyph(
            kind: .arrowRight, width: textMetrics.length(Theme.Layout.harnessHandoffArrowSize),
            color: Color.theme.harnessTextSubtle
          )
          .fixedSize()
          HarnessSearchableText(string: labels.to)
            .harnessSearchPart(.to)
            .font(textMetrics.font(Theme.Typography.harnessHandoffLabel))
            .foregroundStyle(Color.theme.textSecondary)
            .lineLimit(1)
            .truncationMode(.tail)
          if let note = item.excludedMCPNote(l10n) {
            HarnessSearchableText(string: note)
              .harnessSearchPart(.note)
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

  private var rule: some View {
    Rectangle()
      .fill(Color.theme.surface1)
      .frame(height: Theme.Stroke.hairline)
      .frame(minWidth: Theme.Space.bar)
  }

  private var detail: some View {
    VStack(alignment: .leading, spacing: Theme.Space.tick) {
      ForEach(Array(item.detailLines.enumerated()), id: \.offset) { index, line in
        detailLine(line)
          .harnessSearchPart(.line(index))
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

  @ViewBuilder
  private func detailLine(_ line: HarnessParentHandoffItem.DetailLine) -> some View {
    switch line {
    case .text(let text):
      HarnessDisplayTextView(text: text)
    case .heading(let text):
      HarnessDisplayTextView(text: text)
        .padding(.top, Theme.Space.hair)
    case .changedFile(let file):
      changedFileLine(file)
    case .child(let child):
      childLine(child)
    case .more(let text):
      HarnessDisplayTextView(text: text)
        .foregroundStyle(Color.theme.harnessTextSubtle)
    }
  }

  private func changedFileLine(_ file: HarnessParentHandoffFileItem) -> some View {
    let added = file.addedLines ?? 0
    let removed = file.removedLines ?? 0
    return HStack(spacing: Theme.Space.step) {
      HarnessFileLinkText(text: file.displayPath, copyText: file.path) {
        fileLinks.open(HarnessFileOpenRequest(path: file.path, position: nil))
      }
      .font(textMetrics.font(Theme.Typography.harnessHandoffLabel))
      .lineLimit(1)
      .truncationMode(.middle)
      .help(l10n.format(.harnessOpenFileHelp, file.path))
      if added > 0 || removed > 0 {
        HarnessDiffStatsView(stats: HarnessDiffStats(added: added, removed: removed))
      }
    }
  }

  @ViewBuilder
  private func childLine(_ child: HarnessParentHandoffChildItem) -> some View {
    let label = HStack(spacing: Theme.Space.step) {
      HarnessSearchableText(string: child.id)
        .harnessSearchPart(.main)
        .font(textMetrics.font(Theme.Typography.harnessHandoffLabel))
      if let role = child.role {
        HarnessSearchableText(string: role)
          .harnessSearchPart(.note)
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
}
