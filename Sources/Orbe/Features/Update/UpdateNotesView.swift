import AppKit
import SwiftUI

struct UpdateNotesView: View {
  private let notes: UpdateNotes
  private let availableWidth: CGFloat

  init(markdown: String, availableWidth: CGFloat = UpdateChangesCard.notesWidth) {
    notes = UpdateNotes(markdown: markdown)
    self.availableWidth = availableWidth
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.Space.beat) {
      ForEach(Array(notes.sections.enumerated()), id: \.offset) { _, section in
        VStack(alignment: .leading, spacing: Theme.Space.note) {
          if let heading = section.heading {
            UpdateNotesHeadingView(
              level: heading.level, runs: heading.runs, category: section.category)
          }
          if !section.blocks.isEmpty {
            UpdateNotesBlockListView(
              blocks: section.blocks,
              category: section.category,
              availableWidth: availableWidth,
              listDepth: 0,
              unclassifiedBulletDepth: 0,
              inBlockQuote: false,
              blockSpacing: Theme.Space.note)
          }
        }
      }
    }
    .tint(Color.theme.accentPrimary)
  }
}

enum UpdateNotesStyle {
  static let bodyLineSpacing: CGFloat =
    Theme.Typography.body.pointSize * Theme.Typography.lineBody - 15
  static let firstLineHeight: CGFloat =
    Theme.Typography.body.pointSize * Theme.Typography.lineBody
  static let filledBulletDiameter: CGFloat = 4
  static let hollowBulletDiameter: CGFloat = 4.5
  static let glyphBaselineOffset: CGFloat = Theme.Typography.body.capHeight / 2 + 1
  static let maxIndentDepth = 3
  static let taskCheckSize: CGFloat = 8
  static let orderedNumberFont = NSFont.monospacedDigitSystemFont(
    ofSize: Theme.Typography.body.pointSize, weight: .regular)

  static func accent(_ category: UpdateNotes.Category) -> Color {
    switch category {
    case .feature: Color.theme.stateWorking
    case .improvement: Color.theme.stateWaiting
    case .fix: Color.theme.textMuted
    case .neutral: Color.theme.textPrimary
    }
  }

  static func marker(_ category: UpdateNotes.Category) -> String {
    switch category {
    case .feature, .improvement: "＋"
    case .fix: "✓"
    case .neutral: "•"
    }
  }

  static func paragraphText(
    _ runs: [MarkdownInlineRun<URL>], color: Color = Color.theme.textSecondary
  ) -> some View {
    Text(UpdateNotes.attributed(of: runs, codeFont: Font.theme.code))
      .font(Font.theme.body)
      .lineSpacing(bodyLineSpacing)
      .foregroundStyle(color)
      .fixedSize(horizontal: false, vertical: true)
      .padding(.vertical, bodyLineSpacing / 2)
  }
}

struct UpdateNotesHeadingView: View {
  let level: Int
  let runs: [MarkdownInlineRun<URL>]
  let category: UpdateNotes.Category

  var body: some View {
    if category != .neutral || level == 3 {
      Text(UpdateNotes.attributed(of: runs, codeFont: Font.theme.meta.weight(.bold)))
        .font(Font.theme.meta.weight(.bold))
        .foregroundStyle(UpdateNotesStyle.accent(category))
        .tracking(Theme.Typography.trackingLabel)
        .fixedSize(horizontal: false, vertical: true)
    } else if level <= 2 {
      Text(UpdateNotes.attributed(of: runs, codeFont: Font.theme.code.weight(.semibold)))
        .font(Font.theme.body.weight(.semibold))
        .foregroundStyle(Color.theme.textPrimary)
        .fixedSize(horizontal: false, vertical: true)
    } else {
      Text(UpdateNotes.attributed(of: runs, codeFont: Font.theme.caption))
        .font(Font.theme.caption)
        .foregroundStyle(Color.theme.textSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct UpdateNotesBlockListView: View {
  let blocks: [MarkdownBlock<URL>]
  let category: UpdateNotes.Category
  let availableWidth: CGFloat
  let listDepth: Int
  let unclassifiedBulletDepth: Int
  let inBlockQuote: Bool
  let blockSpacing: CGFloat
  var textColor: Color = Color.theme.textSecondary

  var body: some View {
    VStack(alignment: .leading, spacing: blockSpacing) {
      ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
        UpdateNotesBlockView(
          block: block,
          category: category,
          availableWidth: availableWidth,
          listDepth: listDepth,
          unclassifiedBulletDepth: unclassifiedBulletDepth,
          inBlockQuote: inBlockQuote,
          textColor: textColor)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct UpdateNotesBlockView: View {
  let block: MarkdownBlock<URL>
  let category: UpdateNotes.Category
  let availableWidth: CGFloat
  let listDepth: Int
  let unclassifiedBulletDepth: Int
  let inBlockQuote: Bool
  var textColor: Color = Color.theme.textSecondary

  var body: some View {
    switch block {
    case .heading(let level, let runs):
      UpdateNotesHeadingView(level: level, runs: runs, category: .neutral)
    case .paragraph(let runs):
      UpdateNotesStyle.paragraphText(runs, color: textColor)
    case .codeBlock(let language, let code):
      UpdateNotesCodeBlockView(language: language, code: code, availableWidth: availableWidth)
    case .table(let table):
      UpdateNotesTableView(table: table, availableWidth: availableWidth)
    case .list(let list):
      UpdateNotesListView(
        list: list,
        category: category,
        availableWidth: availableWidth,
        listDepth: listDepth,
        unclassifiedBulletDepth: unclassifiedBulletDepth,
        inBlockQuote: inBlockQuote)
    case .blockQuote(let innerBlocks):
      UpdateNotesBlockQuoteView(blocks: innerBlocks, availableWidth: availableWidth)
    case .thematicBreak:
      Rectangle()
        .fill(Color.theme.surface1)
        .frame(height: Theme.Stroke.hairline)
        .padding(.vertical, Theme.Space.tick)
    }
  }
}

struct UpdateNotesListView: View {
  private struct ItemMetrics {
    let usesCategoryMarker: Bool
    let markerWidth: CGFloat
    let contentIndent: CGFloat
    let contentWidth: CGFloat
    let itemColor: Color
    let nextUnclassifiedDepth: Int
  }

  let list: MarkdownList<URL>
  let category: UpdateNotes.Category
  let availableWidth: CGFloat
  let listDepth: Int
  let unclassifiedBulletDepth: Int
  let inBlockQuote: Bool

  @Environment(\.localization) private var l10n

  private var itemSpacing: CGFloat {
    listDepth == 0 ? Theme.Space.note : Theme.Space.tick
  }

  private var orderedColumnWidth: CGFloat {
    guard case .ordered(let start) = list.kind else { return Theme.Space.beat }
    let maxNumber = start + max(0, list.items.count - 1)
    let sample = "\(maxNumber)." as NSString
    let width = ceil(sample.size(withAttributes: [.font: UpdateNotesStyle.orderedNumberFont]).width)
    return max(Theme.Space.beat, width)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: itemSpacing) {
      ForEach(Array(list.items.enumerated()), id: \.offset) { index, item in
        itemView(item: item, index: index)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func itemMetrics(for item: MarkdownListItem<URL>) -> ItemMetrics {
    let usesCategoryMarker =
      !inBlockQuote && listDepth == 0 && item.task == nil && list.kind == .bullet
    let markerWidth = markerColumnWidth(for: item, usesCategoryMarker: usesCategoryMarker)
    let contentIndent = markerWidth + Theme.Space.step
    let contentWidth = max(1, availableWidth - contentIndent)
    let itemColor = item.task == .checked ? Color.theme.textMuted : Color.theme.textSecondary
    let nextUnclassifiedDepth =
      if !usesCategoryMarker, item.task == nil, list.kind == .bullet {
        unclassifiedBulletDepth + 1
      } else {
        0
      }
    return ItemMetrics(
      usesCategoryMarker: usesCategoryMarker,
      markerWidth: markerWidth,
      contentIndent: contentIndent,
      contentWidth: contentWidth,
      itemColor: itemColor,
      nextUnclassifiedDepth: nextUnclassifiedDepth)
  }

  private func itemView(item: MarkdownListItem<URL>, index: Int) -> some View {
    let metrics = itemMetrics(for: item)
    return VStack(alignment: .leading, spacing: Theme.Space.tick) {
      if let first = item.blocks.first {
        firstBlockRow(block: first, item: item, index: index, metrics: metrics)
      }
      ForEach(Array(item.blocks.dropFirst().enumerated()), id: \.offset) { _, block in
        trailingBlockView(block: block, metrics: metrics)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private func firstBlockRow(
    block: MarkdownBlock<URL>,
    item: MarkdownListItem<URL>,
    index: Int,
    metrics: ItemMetrics
  ) -> some View {
    switch block {
    case .paragraph(let runs):
      HStack(alignment: .firstTextBaseline, spacing: Theme.Space.step) {
        markerView(item: item, index: index, metrics: metrics, alignsToBaseline: true)
        UpdateNotesStyle.paragraphText(runs, color: metrics.itemColor)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    case .list(let childList) where listDepth >= UpdateNotesStyle.maxIndentDepth:
      VStack(alignment: .leading, spacing: Theme.Space.tick) {
        markerView(item: item, index: index, metrics: metrics, alignsToBaseline: false)
        childListView(childList, indents: false, metrics: metrics)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    default:
      HStack(alignment: .top, spacing: Theme.Space.step) {
        markerView(item: item, index: index, metrics: metrics, alignsToBaseline: false)
        childBlockView(block, metrics: metrics)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder
  private func trailingBlockView(block: MarkdownBlock<URL>, metrics: ItemMetrics) -> some View {
    if case .list(let childList) = block {
      let indentsChild = listDepth < UpdateNotesStyle.maxIndentDepth
      childListView(childList, indents: indentsChild, metrics: metrics)
        .padding(.leading, indentsChild ? metrics.contentIndent : 0)
    } else {
      childBlockView(block, metrics: metrics)
        .padding(.leading, metrics.contentIndent)
    }
  }

  private func childBlockView(_ block: MarkdownBlock<URL>, metrics: ItemMetrics) -> some View {
    UpdateNotesBlockView(
      block: block,
      category: category,
      availableWidth: metrics.contentWidth,
      listDepth: listDepth + 1,
      unclassifiedBulletDepth: metrics.nextUnclassifiedDepth,
      inBlockQuote: inBlockQuote,
      textColor: metrics.itemColor)
  }

  private func childListView(
    _ childList: MarkdownList<URL>, indents: Bool, metrics: ItemMetrics
  ) -> some View {
    UpdateNotesListView(
      list: childList,
      category: category,
      availableWidth: indents ? metrics.contentWidth : availableWidth,
      listDepth: listDepth + 1,
      unclassifiedBulletDepth: metrics.nextUnclassifiedDepth,
      inBlockQuote: inBlockQuote)
  }

  private func markerColumnWidth(
    for item: MarkdownListItem<URL>, usesCategoryMarker: Bool
  ) -> CGFloat {
    if item.task != nil || usesCategoryMarker { return Theme.Space.beat }
    if case .ordered = list.kind { return orderedColumnWidth }
    return Theme.Space.note
  }

  @ViewBuilder
  private func markerView(
    item: MarkdownListItem<URL>, index: Int, metrics: ItemMetrics, alignsToBaseline: Bool
  ) -> some View {
    if let task = item.task {
      glyphMarker(
        taskBox(checked: task == .checked),
        width: metrics.markerWidth, alignsToBaseline: alignsToBaseline)
    } else if metrics.usesCategoryMarker {
      Text(UpdateNotesStyle.marker(category))
        .font(Font.theme.body)
        .foregroundStyle(UpdateNotesStyle.accent(category))
        .frame(width: metrics.markerWidth)
        .padding(.vertical, alignsToBaseline ? 0 : UpdateNotesStyle.bodyLineSpacing / 2)
    } else if case .ordered(let start) = list.kind {
      Text(verbatim: "\(start + index).")
        .font(Font.theme.body.monospacedDigit())
        .foregroundStyle(Color.theme.textMuted)
        .frame(width: metrics.markerWidth, alignment: .trailing)
        .padding(.vertical, alignsToBaseline ? 0 : UpdateNotesStyle.bodyLineSpacing / 2)
    } else {
      glyphMarker(
        nestedBullet(depth: unclassifiedBulletDepth),
        width: metrics.markerWidth, alignsToBaseline: alignsToBaseline)
    }
  }

  @ViewBuilder
  private func glyphMarker<Glyph: View>(
    _ glyph: Glyph, width: CGFloat, alignsToBaseline: Bool
  ) -> some View {
    if alignsToBaseline {
      glyph
        .frame(width: width)
        .alignmentGuide(.firstTextBaseline) { d in
          d[VerticalAlignment.center] + UpdateNotesStyle.glyphBaselineOffset
        }
    } else {
      glyph
        .frame(width: width, height: UpdateNotesStyle.firstLineHeight, alignment: .center)
    }
  }

  @ViewBuilder
  private func nestedBullet(depth: Int) -> some View {
    if depth == 0 {
      Circle()
        .fill(Color.theme.textMuted)
        .frame(
          width: UpdateNotesStyle.filledBulletDiameter,
          height: UpdateNotesStyle.filledBulletDiameter)
    } else {
      Circle()
        .strokeBorder(Color.theme.textMuted, lineWidth: Theme.Stroke.hairline)
        .frame(
          width: UpdateNotesStyle.hollowBulletDiameter,
          height: UpdateNotesStyle.hollowBulletDiameter)
    }
  }

  private func taskBox(checked: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.xs)
    let label = l10n.string(
      checked ? .harnessMarkdownTaskChecked : .harnessMarkdownTaskUnchecked)
    return ZStack {
      if checked {
        shape.fill(Color.theme.accentPrimary)
        MarkGlyph(
          kind: .success,
          width: UpdateNotesStyle.taskCheckSize,
          color: Color.theme.accentCheckStroke)
      } else {
        shape.fill(Color.theme.bgSunken)
          .overlay {
            shape.strokeBorder(Color.theme.surface2, lineWidth: Theme.Stroke.hairline)
          }
      }
    }
    .frame(width: Theme.Space.beat, height: Theme.Space.beat)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
  }
}
