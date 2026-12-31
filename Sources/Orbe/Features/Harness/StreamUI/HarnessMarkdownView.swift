import AppKit
import SwiftUI

struct HarnessMarkdownView: View {
  let blocks: [HarnessMarkdownBlock]
  let highlightStore: HarnessCodeHighlightStore
  var showsStreamingCaret = false
  var isStaticPreview = false

  var body: some View {
    let caret = showsStreamingCaret ? HarnessStreamingCaret(isStatic: isStaticPreview) : nil
    HarnessMarkdownBlockListView(
      blocks: blocks,
      highlightStore: highlightStore,
      baseTextColor: Theme.Color.textPrimary,
      bulletDepth: 0,
      inListItem: false,
      isStaticPreview: isStaticPreview,
      caret: caret
    )
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct SpacedRow<Element> {
  let index: Int
  let element: Element
  let topGap: CGFloat
}

private func spacedRows<Element>(_ elements: [Element], gap: (Element, Element) -> CGFloat)
  -> [SpacedRow<Element>]
{
  elements.enumerated().map { index, element in
    let topGap = index == 0 ? 0 : gap(elements[index - 1], element)
    return SpacedRow(index: index, element: element, topGap: topGap)
  }
}

private struct HarnessMarkdownBlockListView: View {
  let blocks: [HarnessMarkdownBlock]
  let highlightStore: HarnessCodeHighlightStore
  let baseTextColor: NSColor
  let bulletDepth: Int
  let inListItem: Bool
  let isStaticPreview: Bool
  let caret: HarnessStreamingCaret?

  @Environment(\.harnessTextMetrics) private var textMetrics

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if blocks.isEmpty {
        if let caret {
          HarnessStreamingCaretBar(caret: caret)
        }
      } else {
        let rows = spacedRows(blocks) { previous, block in
          HarnessMarkdownSpacing.gap(
            after: previous, before: block, inListItem: inListItem, textMetrics: textMetrics)
        }
        ForEach(rows, id: \.index) { row in
          let blockCaret = row.index == blocks.count - 1 ? caret : nil
          blockView(row.element, caret: blockCaret)
            .harnessSearchPart(.block(row.index))
            .padding(.top, row.topGap)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var framePadY: CGFloat { textMetrics.length(Theme.Layout.harnessMdFramePadY) }

  @ViewBuilder
  private func blockView(
    _ block: HarnessMarkdownBlock, caret blockCaret: HarnessStreamingCaret?
  ) -> some View {
    switch block {
    case .heading(let level, let runs):
      headingView(level: level, runs: runs, caret: blockCaret)
    case .paragraph(let runs):
      HarnessMarkdownInlineTextView(
        runs: runs,
        baseFont: textMetrics.nsFont(Theme.Typography.harnessMdBody),
        lineHeight: Theme.Typography.harnessMdBodyLineHeight,
        baseColor: baseTextColor,
        caret: blockCaret
      )
    case .codeBlock(let language, let code):
      HarnessMarkdownCodeBlockView(
        language: language,
        code: code,
        highlightStore: highlightStore,
        isStreamingTail: blockCaret != nil,
        isStaticPreview: isStaticPreview,
        caret: blockCaret
      )
      .padding(.vertical, framePadY)
    case .table(let table):
      HarnessMarkdownTableView(table: table, baseTextColor: baseTextColor, caret: blockCaret)
        .padding(.vertical, framePadY)
    case .list(let list):
      HarnessMarkdownListView(
        list: list,
        highlightStore: highlightStore,
        baseTextColor: baseTextColor,
        bulletDepth: bulletDepth,
        isStaticPreview: isStaticPreview,
        caret: blockCaret
      )
    case .blockQuote(let innerBlocks):
      blockQuoteView(blocks: innerBlocks, caret: blockCaret)
        .padding(.vertical, framePadY)
    case .thematicBreak:
      thematicBreakView(caret: blockCaret)
    }
  }

  private func headingView(
    level: Int, runs: [HarnessMarkdownInlineRun], caret blockCaret: HarnessStreamingCaret?
  ) -> some View {
    let spec = HarnessMarkdownSpacing.headingSpec(for: level, textMetrics: textMetrics)
    return VStack(alignment: .leading, spacing: 0) {
      HarnessMarkdownInlineTextView(
        runs: runs,
        baseFont: spec.font,
        lineHeight: Theme.Typography.harnessMdHeadingLineHeight,
        tracking: spec.tracking,
        baseColor: baseTextColor,
        caret: blockCaret
      )
      if spec.hasRule {
        Rectangle()
          .fill(Color.theme.surface1)
          .frame(height: Theme.Stroke.hairline)
          .padding(.top, spec.ruleBottomPad)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func blockQuoteView(
    blocks innerBlocks: [HarnessMarkdownBlock], caret blockCaret: HarnessStreamingCaret?
  ) -> some View {
    let radius = Theme.Layout.harnessMdQuoteRadius
    let shape = UnevenRoundedRectangle(
      topLeadingRadius: 0, bottomLeadingRadius: 0,
      bottomTrailingRadius: radius, topTrailingRadius: radius)
    return HarnessMarkdownBlockListView(
      blocks: innerBlocks,
      highlightStore: highlightStore,
      baseTextColor: Theme.Color.textSecondary,
      bulletDepth: bulletDepth,
      inListItem: false,
      isStaticPreview: isStaticPreview,
      caret: blockCaret
    )
    .padding(.vertical, Theme.Layout.harnessMdQuotePadY)
    .padding(.leading, Theme.Layout.harnessMdQuoteBarWidth + Theme.Layout.harnessMdQuotePadX)
    .padding(.trailing, Theme.Layout.harnessMdQuotePadX)
    .background(shape.fill(Color.theme.harnessMdQuoteBg))
    .overlay(alignment: .leading) {
      Rectangle()
        .fill(Color.theme.harnessMdQuoteBar)
        .frame(width: Theme.Layout.harnessMdQuoteBarWidth)
    }
    .clipShape(shape)
  }

  private func thematicBreakView(caret blockCaret: HarnessStreamingCaret?) -> some View {
    VStack(alignment: .leading, spacing: textMetrics.length(Theme.Space.note)) {
      Rectangle()
        .fill(Color.theme.surface1)
        .frame(height: Theme.Stroke.hairline)
      if let blockCaret {
        HarnessStreamingCaretBar(caret: blockCaret)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct HarnessMarkdownListView: View {
  let list: HarnessMarkdownList
  let highlightStore: HarnessCodeHighlightStore
  let baseTextColor: NSColor
  let bulletDepth: Int
  let isStaticPreview: Bool
  let caret: HarnessStreamingCaret?

  @Environment(\.localization) private var localization
  @Environment(\.harnessTextMetrics) private var textMetrics

  private var firstLineCenterY: CGFloat {
    textMetrics.length(
      Theme.Typography.harnessMdBody.pointSize * Theme.Typography.harnessMdBodyLineHeight) / 2
  }

  private var orderedLeadWidth: CGFloat {
    let minWidth = textMetrics.length(Theme.Layout.harnessMdOrderedMinLeadWidth)
    guard case .ordered(let start) = list.kind else { return minWidth }
    let maxNumber = start + max(0, list.items.count - 1)
    let sample = "\(maxNumber)." as NSString
    let font = textMetrics.nsFont(Theme.Typography.harnessMdListNumber)
    return max(minWidth, ceil(sample.size(withAttributes: [.font: font]).width))
  }

  var body: some View {
    let rows = spacedRows(list.items) { previous, item in
      HarnessMarkdownSpacing.listItemGap(
        after: previous, before: item, isTight: list.isTight, textMetrics: textMetrics)
    }
    VStack(alignment: .leading, spacing: 0) {
      ForEach(rows, id: \.index) { row in
        let itemCaret = row.index == list.items.count - 1 ? caret : nil
        listItemRow(item: row.element, index: row.index, caret: itemCaret)
          .padding(.top, row.topGap)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func listItemRow(
    item: HarnessMarkdownListItem, index: Int, caret itemCaret: HarnessStreamingCaret?
  ) -> some View {
    let itemTextColor = item.task == .checked ? Theme.Color.textMuted : baseTextColor
    let nextBulletDepth: Int = {
      if item.task != nil { return bulletDepth }
      if case .bullet = list.kind { return bulletDepth + 1 }
      return bulletDepth
    }()
    let spacing: CGFloat = {
      if item.task != nil { return Theme.Layout.harnessMdTaskGap }
      if case .ordered = list.kind { return Theme.Layout.harnessMdOrderedGap }
      return Theme.Layout.harnessMdBulletGap
    }()
    return HStack(alignment: .top, spacing: textMetrics.length(spacing)) {
      markerView(for: item, index: index)
      HarnessMarkdownBlockListView(
        blocks: item.blocks,
        highlightStore: highlightStore,
        baseTextColor: itemTextColor,
        bulletDepth: nextBulletDepth,
        inListItem: true,
        isStaticPreview: isStaticPreview,
        caret: itemCaret
      )
      .harnessSearchPart(.listItem(index))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private func markerView(for item: HarnessMarkdownListItem, index: Int) -> some View {
    if let task = item.task {
      taskBoxView(checked: task == .checked)
        .padding(
          .top, max(0, firstLineCenterY - textMetrics.length(Theme.Layout.harnessMdTaskBoxSize) / 2)
        )
    } else {
      switch list.kind {
      case .ordered(let start):
        let bodyExtra = textMetrics.nsFont(Theme.Typography.harnessMdBody).extraLeading(
          lineHeight: Theme.Typography.harnessMdBodyLineHeight)
        Text(verbatim: "\(start + index).")
          .font(textMetrics.font(Theme.Typography.harnessMdListNumber))
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .frame(width: orderedLeadWidth, alignment: .trailing)
          .padding(.top, bodyExtra / 2 + textMetrics.length(1))
      case .bullet:
        bulletShapeView(depth: bulletDepth)
          .frame(
            width: textMetrics.length(Theme.Layout.harnessMdBulletLeadWidth),
            height: firstLineCenterY * 2,
            alignment: .trailing
          )
      }
    }
  }

  private func taskBoxView(checked: Bool) -> some View {
    let size = textMetrics.length(Theme.Layout.harnessMdTaskBoxSize)
    let shape = RoundedRectangle(
      cornerRadius: textMetrics.length(Theme.Layout.harnessMdTaskBoxRadius))
    let label = localization.string(
      checked ? .harnessMarkdownTaskChecked : .harnessMarkdownTaskUnchecked)
    return ZStack {
      if checked {
        shape.fill(Color.theme.accentPrimary)
        MarkGlyph(
          kind: .success,
          width: textMetrics.length(Theme.Layout.harnessMdTaskCheckSize),
          color: Color.theme.accentCheckStroke
        )
      } else {
        shape.fill(Color.theme.harnessMdCheckEmptyBg)
          .overlay {
            shape.strokeBorder(
              Color.theme.harnessMdCheckEmptyBorder, lineWidth: Theme.Stroke.hairline)
          }
      }
    }
    .frame(width: size, height: size)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(label)
  }

  @ViewBuilder
  private func bulletShapeView(depth: Int) -> some View {
    let size = textMetrics.length(Theme.Layout.harnessMdBulletSize)
    switch depth {
    case 0:
      Circle()
        .fill(Color.theme.harnessTextSubtle)
        .frame(width: size, height: size)
    case 1:
      Circle()
        .strokeBorder(
          Color.theme.harnessTextSubtle,
          lineWidth: textMetrics.length(Theme.Layout.harnessMdBulletRingStroke)
        )
        .frame(width: size, height: size)
    default:
      let squareSize = textMetrics.length(Theme.Layout.harnessMdBulletSquareSize)
      RoundedRectangle(
        cornerRadius: textMetrics.length(Theme.Layout.harnessMdBulletSquareRadius)
      )
      .fill(Color.theme.harnessTextSubtle)
      .frame(width: squareSize, height: squareSize)
    }
  }
}
