import SwiftUI

/// 枠なしの静かな 1 行折りたたみログ行と展開ボディ（ツール・委譲・組・モデル・中断・失敗・通知）。
struct HarnessStreamLogRowView: View {
  let item: HarnessStreamLogItem
  let isExpanded: Bool
  let onToggle: () -> Void
  let onOpenSession: (String) -> Void

  @Environment(\.localization) private var localization
  @State private var isHovered = false
  @State private var isOpenHovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      headerRow
      if isExpanded, item.isExpandable {
        expandedBody
      }
    }
    .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
    .padding(.vertical, Theme.Space.hair)
  }

  private var headerRow: some View {
    HStack(spacing: Theme.Layout.harnessLogRowGap) {
      if item.isExpandable {
        Button(action: onToggle) {
          headerLabel
        }
        .buttonStyle(.plain)
      } else {
        headerLabel
      }

      if let openId = item.openSessionId {
        openSessionButton(openId)
      }
    }
    .padding(.horizontal, Theme.Layout.harnessLogRowPadX)
    .padding(.vertical, Theme.Layout.harnessLogRowPadY)
    .background(rowBackground)
    .clipShape(RoundedRectangle(cornerRadius: Theme.Layout.harnessLogRowRadius))
    .padding(.leading, -Theme.Layout.harnessLogRowPadX)
    .onHover { isHovered = $0 }
  }

  private var headerLabel: some View {
    HStack(spacing: Theme.Layout.harnessLogRowGap) {
      dotGlyph
        .frame(width: Theme.Layout.harnessLogDotWidth, alignment: .center)
      Text(item.verb.resolve(with: localization))
        .font(Font.theme.harnessLogRow)
        .foregroundStyle(verbColor)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .frame(minWidth: Theme.Layout.harnessLogVerbMinWidth, alignment: .leading)
      Text(item.main.resolve(with: localization))
        .font(Font.theme.harnessLogRow)
        .foregroundStyle(mainColor)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 0)
      if let stats = item.diffStats {
        diffStatsView(stats)
      }
      if let note = item.note {
        Text(note.resolve(with: localization))
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .lineLimit(1)
          .truncationMode(.tail)
      }
    }
    .contentShape(Rectangle())
  }

  private var rowBackground: Color {
    if item.isWarningEmphasis {
      return isHovered ? Color.theme.harnessBannerWarningBg : Color.theme.tintWaiting
    }
    return isHovered && item.isExpandable
      ? Color.theme.surfaceInk.opacity(Theme.Opacity.harnessLogRowHover) : .clear
  }

  private var verbColor: Color {
    switch item.dot {
    case .failure: Color.theme.danger
    case .warning: Color.theme.conflict
    case .working: Color.theme.stateWorking
    case .waiting: Color.theme.stateWaiting
    case .done, .idle: Color.theme.textMuted
    case .chevron: Color.theme.textSecondary
    }
  }

  private var mainColor: Color {
    if item.isWarningEmphasis { return Color.theme.textPrimary }
    return isHovered && item.isExpandable ? Color.theme.textSecondary : Color.theme.textMuted
  }

  @ViewBuilder
  private var dotGlyph: some View {
    switch item.dot {
    case .chevron:
      if item.isExpandable {
        MarkGlyph(
          kind: isExpanded ? .chevronDown : .chevronRight,
          width: Theme.Layout.harnessLogChevronSize,
          color: Color.theme.harnessTextSubtle
        )
      } else {
        Color.clear
      }
    case .working:
      StatusGlyphView(kind: .working, size: Theme.Layout.harnessLogGlyphSize)
    case .waiting:
      StatusGlyphView(kind: .waiting, size: Theme.Layout.harnessLogGlyphSize)
    case .done:
      MarkGlyph(
        kind: .success,
        width: Theme.Layout.harnessLogGlyphSize,
        color: Color.theme.harnessTextSubtle
      )
    case .idle:
      StatusGlyphView(kind: .idle, size: Theme.Layout.harnessLogGlyphSize)
    case .failure:
      MarkGlyph(
        kind: .failure,
        width: Theme.Layout.harnessLogGlyphSize,
        color: Color.theme.danger
      )
    case .warning:
      MarkGlyph(
        kind: .warning,
        width: Theme.Layout.harnessLogGlyphSize,
        color: Color.theme.conflict
      )
    }
  }

  private func diffStatsView(_ stats: HarnessDiffStats) -> some View {
    HStack(spacing: Theme.Space.tick) {
      if stats.added > 0 {
        Text(verbatim: "+\(stats.added)")
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.diffAdded)
      }
      if stats.removed > 0 {
        Text(verbatim: "−\(stats.removed)")
          .font(Font.theme.harnessMeta)
          .foregroundStyle(Color.theme.diffRemoved)
      }
    }
    .fixedSize()
  }

  private func openSessionButton(_ sessionId: String) -> some View {
    Button {
      onOpenSession(sessionId)
    } label: {
      HStack(spacing: Theme.Space.hair) {
        Text(localization.string(.harnessActionOpenSession))
          .font(Font.theme.harnessLogAction)
        MarkGlyph(
          kind: .chevronRight,
          width: Theme.Layout.harnessLogChevronSize,
          color: isOpenHovered ? Color.theme.accentBright : Color.theme.textMuted
        )
      }
      .foregroundStyle(isOpenHovered ? Color.theme.accentBright : Color.theme.textMuted)
      .padding(.horizontal, Theme.Space.tick)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isOpenHovered = $0 }
    .fixedSize()
  }

  private var expandedBody: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      ForEach(item.bodyBlocks.indices, id: \.self) { index in
        bodyBlockView(item.bodyBlocks[index])
      }
    }
    .padding(.leading, Theme.Layout.harnessLogBodyPadLeading)
    .padding(.vertical, Theme.Layout.harnessLogBodyPadY)
    .overlay(alignment: .leading) {
      Rectangle()
        .fill(Color.theme.harnessLogGuide)
        .frame(width: Theme.Stroke.hairline)
    }
    .padding(.leading, Theme.Layout.harnessLogBodyIndent)
    .padding(.top, Theme.Space.tick)
    .padding(.bottom, Theme.Space.step)
  }

  @ViewBuilder
  private func bodyBlockView(_ block: HarnessStreamLogItem.BodyBlock) -> some View {
    switch block {
    case .prose(let text):
      Text(verbatim: text)
        .font(Font.theme.harnessLogBodyProse)
        .lineSpacing(
          Theme.Typography.harnessLogBodyProse.extraLeading(lineHeight: Theme.Typography.lineBody)
        )
        .foregroundStyle(Color.theme.textSecondary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    case .code(let text):
      Text(verbatim: text)
        .font(Font.theme.harnessLogBodyCode)
        .lineSpacing(
          Theme.Typography.harnessLogBodyCode.extraLeading(
            lineHeight: Theme.Typography.lineTerminal)
        )
        .foregroundStyle(Color.theme.textMuted)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    case .diff(let path, let result, let allowsEditorInspect):
      HarnessDiffBlockView(
        path: path, result: result, allowsEditorInspect: allowsEditorInspect)
    case .detailLine(let text):
      Text(text.resolve(with: localization))
        .font(Font.theme.harnessLogBodyCode)
        .foregroundStyle(Color.theme.textMuted)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    case .sessionLink(let sessionId, let label):
      Button {
        onOpenSession(sessionId)
      } label: {
        HStack(spacing: Theme.Space.hair) {
          Text(label.resolve(with: localization))
            .font(Font.theme.harnessLogAction)
          MarkGlyph(
            kind: .chevronRight,
            width: Theme.Layout.harnessLogChevronSize,
            color: Color.theme.accentBright
          )
        }
        .foregroundStyle(Color.theme.accentBright)
      }
      .buttonStyle(.plain)
    }
  }
}
