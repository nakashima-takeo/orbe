import AppKit
import SwiftUI

/// ハーネス単一ストリームの Assistant 本文を、専用構造化ツリー（`[HarnessMarkdownBlock]`）から描画する SwiftUI ビュー。
/// 見出し H1〜H6・非対称縦リズム・電紫インラインコード・非同期彩色コードブロック・ネイティブ表・ネストリスト＆タスクリスト・
/// 淡面引用・水平線・常時下線リンク・全バリアント末尾キャレットを担う。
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
      inTightList: false,
      inListItem: false,
      isStaticPreview: isStaticPreview,
      caret: caret
    )
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// ブロック列を CSS マージン相殺準拠の非対称縦リズムで縦積みする再帰ビュー。
private struct HarnessMarkdownBlockListView: View {
  let blocks: [HarnessMarkdownBlock]
  let highlightStore: HarnessCodeHighlightStore
  let baseTextColor: NSColor
  let bulletDepth: Int
  let inTightList: Bool
  let inListItem: Bool
  let isStaticPreview: Bool
  let caret: HarnessStreamingCaret?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if blocks.isEmpty {
        if let caret {
          HarnessStreamingCaretBar(caret: caret)
        }
      } else {
        ForEach(blocks.indices, id: \.self) { index in
          let topGap =
            index > 0
            ? HarnessMarkdownSpacing.gap(
              after: blocks[index - 1], before: blocks[index],
              inTightList: inTightList, inListItem: inListItem)
            : 0
          let blockCaret = index == blocks.count - 1 ? caret : nil
          blockView(blocks[index], caret: blockCaret)
            .harnessSearchPart(.block(index))
            .padding(.top, topGap)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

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
        baseFont: Theme.Typography.harnessMdBody,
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
    case .table(let table):
      HarnessMarkdownTableView(table: table, baseTextColor: baseTextColor, caret: blockCaret)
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
    case .thematicBreak:
      thematicBreakView(caret: blockCaret)
    }
  }

  private func headingView(
    level: Int, runs: [HarnessMarkdownInlineRun], caret blockCaret: HarnessStreamingCaret?
  ) -> some View {
    let spec = HarnessMarkdownSpacing.headingSpec(for: level)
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
      inTightList: false,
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
    VStack(alignment: .leading, spacing: Theme.Space.note) {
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

/// 箇条書き（3 段マーカー変化）・番号付き（等幅右揃え）・タスクリスト（自作チェックボックス）ビュー。
private struct HarnessMarkdownListView: View {
  let list: HarnessMarkdownList
  let highlightStore: HarnessCodeHighlightStore
  let baseTextColor: NSColor
  let bulletDepth: Int
  let isStaticPreview: Bool
  let caret: HarnessStreamingCaret?

  @Environment(\.localization) private var localization

  private var itemGap: CGFloat {
    list.isTight ? Theme.Layout.harnessMdListTightGap : Theme.Layout.harnessMdListLooseGap
  }

  private var firstLineCenterY: CGFloat {
    Theme.Typography.harnessMdBody.pointSize * Theme.Typography.harnessMdBodyLineHeight / 2
  }

  private var orderedLeadWidth: CGFloat {
    guard case .ordered(let start) = list.kind else {
      return Theme.Layout.harnessMdOrderedMinLeadWidth
    }
    let maxNumber = start + max(0, list.items.count - 1)
    let sample = "\(maxNumber)." as NSString
    let measured = ceil(
      sample.size(withAttributes: [.font: Theme.Typography.harnessMdListNumber]).width)
    return max(Theme.Layout.harnessMdOrderedMinLeadWidth, measured)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: itemGap) {
      ForEach(list.items.indices, id: \.self) { index in
        let item = list.items[index]
        let itemCaret = index == list.items.count - 1 ? caret : nil
        listItemRow(item: item, index: index, caret: itemCaret)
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
    return HStack(alignment: .top, spacing: spacing) {
      markerView(for: item, index: index)
      HarnessMarkdownBlockListView(
        blocks: item.blocks,
        highlightStore: highlightStore,
        baseTextColor: itemTextColor,
        bulletDepth: nextBulletDepth,
        inTightList: list.isTight,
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
        .padding(.top, max(0, firstLineCenterY - Theme.Layout.harnessMdTaskBoxSize / 2))
    } else {
      switch list.kind {
      case .ordered(let start):
        let bodyExtra = Theme.Typography.harnessMdBody.extraLeading(
          lineHeight: Theme.Typography.harnessMdBodyLineHeight)
        Text(verbatim: "\(start + index).")
          .font(Font.theme.harnessMdListNumber)
          .foregroundStyle(Color.theme.harnessTextSubtle)
          .frame(width: orderedLeadWidth, alignment: .trailing)
          .padding(.top, bodyExtra / 2 + 1)
      case .bullet:
        bulletShapeView(depth: bulletDepth)
          .frame(
            width: Theme.Layout.harnessMdBulletLeadWidth,
            height: firstLineCenterY * 2,
            alignment: .trailing
          )
      }
    }
  }

  private func taskBoxView(checked: Bool) -> some View {
    let size = Theme.Layout.harnessMdTaskBoxSize
    let shape = RoundedRectangle(cornerRadius: Theme.Layout.harnessMdTaskBoxRadius)
    let label = localization.string(
      checked ? .harnessMarkdownTaskChecked : .harnessMarkdownTaskUnchecked)
    return ZStack {
      if checked {
        shape.fill(Color.theme.accentPrimary)
        MarkGlyph(
          kind: .success,
          width: Theme.Layout.harnessMdTaskCheckSize,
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
    switch depth {
    case 0:
      Circle()
        .fill(Color.theme.harnessTextSubtle)
        .frame(width: Theme.Layout.harnessMdBulletSize, height: Theme.Layout.harnessMdBulletSize)
    case 1:
      Circle()
        .strokeBorder(
          Color.theme.harnessTextSubtle, lineWidth: Theme.Layout.harnessMdBulletRingStroke
        )
        .frame(width: Theme.Layout.harnessMdBulletSize, height: Theme.Layout.harnessMdBulletSize)
    default:
      RoundedRectangle(cornerRadius: Theme.Layout.harnessMdBulletSquareRadius)
        .fill(Color.theme.harnessTextSubtle)
        .frame(
          width: Theme.Layout.harnessMdBulletSquareSize,
          height: Theme.Layout.harnessMdBulletSquareSize)
    }
  }
}
