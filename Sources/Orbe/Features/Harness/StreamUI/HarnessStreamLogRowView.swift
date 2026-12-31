import SwiftUI

struct HarnessStreamLogRowView: View {
  let item: HarnessStreamLogItem
  let isExpanded: Bool
  let fileLinks: HarnessFileLinkContext
  let onToggle: () -> Void
  let onOpenSession: (String) -> Void

  @Environment(\.localization) private var localization
  @Environment(\.harnessTextMetrics) private var textMetrics
  @State private var isHovered = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      headerRow
      if isExpanded, item.isExpandable {
        expandedBody
      }
    }
    .padding(.horizontal, Theme.Layout.harnessStreamBodyInset)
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
        HarnessLogOpenButton { onOpenSession(openId) }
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
      HarnessLogDotGlyph(
        dot: item.dot, isExpandable: item.isExpandable, isExpanded: isExpanded)
      HarnessSearchableText(string: item.verb.resolve(with: localization))
        .harnessSearchPart(.verb)
        .font(textMetrics.font(Theme.Typography.harnessLogRow))
        .foregroundStyle(verbColor)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .frame(
          minWidth: textMetrics.length(Theme.Layout.harnessLogVerbMinWidth), alignment: .leading)
      HarnessSearchableText(string: item.main.resolve(with: localization))
        .harnessSearchPart(.main)
        .font(textMetrics.font(Theme.Typography.harnessLogRow))
        .foregroundStyle(mainColor)
        .lineLimit(1)
        .truncationMode(.tail)
      Spacer(minLength: 0)
      if let note = item.note {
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
    case .waiting: Color.theme.stateWaiting
    case .done, .idle: Color.theme.textMuted
    case .chevron: Color.theme.textSecondary
    }
  }

  private var mainColor: Color {
    if item.isWarningEmphasis { return Color.theme.textPrimary }
    return isHovered && item.isExpandable ? Color.theme.textSecondary : Color.theme.textMuted
  }

  private var expandedBody: some View {
    HarnessStreamLogBodyView(content: item.body, fileLinks: fileLinks, onOpenSession: onOpenSession)
      .harnessExpandedFocusScope(item.id)
      .padding(.vertical, Theme.Layout.harnessLogBodyPadY)
      .harnessGuideRail(
        indent: textMetrics.length(Theme.Layout.harnessLogBodyIndent),
        padLeading: textMetrics.length(Theme.Layout.harnessLogBodyPadLeading)
      )
      .padding(.top, Theme.Space.tick)
      .padding(.bottom, Theme.Space.step)
  }
}

struct HarnessLogOpenButton: View {
  let action: () -> Void

  @Environment(\.localization) private var localization
  @Environment(\.harnessTextMetrics) private var textMetrics
  @State private var isHovered = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: Theme.Space.hair) {
        Text(localization.string(.harnessActionOpen))
          .font(textMetrics.font(Theme.Typography.harnessLogAction))
        MarkGlyph(
          kind: .chevronRight,
          width: textMetrics.length(Theme.Layout.harnessLogChevronSize),
          color: isHovered ? Color.theme.accentBright : Color.theme.harnessTextSubtle
        )
      }
      .foregroundStyle(isHovered ? Color.theme.accentBright : Color.theme.harnessTextSubtle)
      .padding(.horizontal, Theme.Space.tick)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .fixedSize()
  }
}

struct HarnessLogDotGlyph: View {
  let dot: HarnessStreamLogItem.DotKind
  let isExpandable: Bool
  let isExpanded: Bool

  @Environment(\.harnessTextMetrics) private var textMetrics

  var body: some View {
    glyph
      .frame(width: textMetrics.length(Theme.Layout.harnessLogDotWidth), alignment: .center)
  }

  @ViewBuilder
  private var glyph: some View {
    switch dot {
    case .chevron:
      if isExpandable {
        MarkGlyph(
          kind: isExpanded ? .chevronDown : .chevronRight,
          width: textMetrics.length(Theme.Layout.harnessLogChevronSize),
          color: Color.theme.harnessTextSubtle
        )
      } else {
        Color.clear
      }
    case .waiting:
      StatusGlyphView(kind: .waiting, size: textMetrics.length(Theme.Layout.harnessLogGlyphSize))
    case .done:
      MarkGlyph(
        kind: .success,
        width: textMetrics.length(Theme.Layout.harnessLogGlyphSize),
        color: Color.theme.harnessTextSubtle
      )
    case .idle:
      StatusGlyphView(kind: .idle, size: textMetrics.length(Theme.Layout.harnessLogGlyphSize))
    case .failure:
      MarkGlyph(
        kind: .failure,
        width: textMetrics.length(Theme.Layout.harnessLogGlyphSize),
        color: Color.theme.danger
      )
    case .warning:
      MarkGlyph(
        kind: .warning,
        width: textMetrics.length(Theme.Layout.harnessLogGlyphSize),
        color: Color.theme.conflict
      )
    }
  }
}

struct HarnessDiffStatsView: View {
  let stats: HarnessDiffStats

  @Environment(\.harnessTextMetrics) private var textMetrics

  var body: some View {
    HStack(spacing: Theme.Space.tick) {
      if stats.added > 0 {
        Text(verbatim: "+\(stats.added)")
          .font(textMetrics.font(Theme.Typography.harnessMeta))
          .foregroundStyle(Color.theme.diffAdded)
      }
      if stats.removed > 0 {
        Text(verbatim: "−\(stats.removed)")
          .font(textMetrics.font(Theme.Typography.harnessMeta))
          .foregroundStyle(Color.theme.diffRemoved)
      }
    }
    .fixedSize()
  }
}

struct HarnessStreamLogBodyView: View {
  let content: HarnessStreamLogItem.Body
  let fileLinks: HarnessFileLinkContext
  let onOpenSession: (String) -> Void

  @Environment(\.localization) private var localization
  @Environment(\.harnessTextMetrics) private var textMetrics

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.note) {
      ForEach(Array(zip(content.ids, content.blocks.enumerated())), id: \.0) { id, block in
        blockView(block.element)
          .harnessLogFocusPart(.body(id))
          .harnessSearchPart(.body(block.offset))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private func blockView(_ block: HarnessStreamLogItem.BodyBlock) -> some View {
    switch block {
    case .prose(let text):
      HarnessSearchableText(string: text)
        .font(textMetrics.font(Theme.Typography.harnessLogBodyProse))
        .lineSpacing(
          textMetrics.nsFont(Theme.Typography.harnessLogBodyProse).extraLeading(
            lineHeight: Theme.Typography.lineBody)
        )
        .foregroundStyle(Color.theme.textSecondary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .harnessStreamFocusAnchor()
    case .code(let text), .toolOutput(let text):
      HarnessSearchableText(string: text)
        .font(textMetrics.font(Theme.Typography.harnessLogBodyCode))
        .lineSpacing(
          textMetrics.nsFont(Theme.Typography.harnessLogBodyCode).extraLeading(
            lineHeight: Theme.Typography.lineTerminal)
        )
        .foregroundStyle(Color.theme.textMuted)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .harnessStreamFocusAnchor()
    case .diff(let path, let result, let source):
      HarnessDiffBlockView(
        path: path, result: result,
        link: source.map { HarnessDiffLink(source: $0, files: fileLinks) })
    case .detailLine(let text):
      HarnessDisplayTextView(text: text)
        .font(textMetrics.font(Theme.Typography.harnessLogBodyCode))
        .foregroundStyle(Color.theme.textMuted)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .harnessStreamFocusAnchor()
    case .sessionLink(let sessionId, let label):
      Button {
        onOpenSession(sessionId)
      } label: {
        HStack(spacing: Theme.Space.hair) {
          Text(label.resolve(with: localization))
            .font(textMetrics.font(Theme.Typography.harnessLogAction))
          MarkGlyph(
            kind: .chevronRight,
            width: textMetrics.length(Theme.Layout.harnessLogChevronSize),
            color: Color.theme.accentBright
          )
        }
        .foregroundStyle(Color.theme.accentBright)
      }
      .buttonStyle(.plain)
      .frame(maxWidth: .infinity, alignment: .leading)
      .harnessStreamFocusAnchor()
    }
  }
}

extension View {
  func harnessGuideRail(indent: CGFloat, padLeading: CGFloat) -> some View {
    padding(.leading, padLeading)
      .overlay(alignment: .leading) {
        Rectangle()
          .fill(Color.theme.harnessLogGuide)
          .frame(width: Theme.Stroke.hairline)
      }
      .padding(.leading, indent)
  }
}
