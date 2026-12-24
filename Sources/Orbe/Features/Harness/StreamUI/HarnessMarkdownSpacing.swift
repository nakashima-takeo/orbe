import AppKit

/// ハーネス Assistant Markdown の見出し仕様と CSS マージン相殺準拠の縦リズム規則。
enum HarnessMarkdownSpacing {
  struct HeadingSpec {
    let font: NSFont
    let tracking: CGFloat
    let hasRule: Bool
    let ruleBottomPad: CGFloat
  }

  static func headingSpec(for level: Int, textMetrics: HarnessTextMetrics) -> HeadingSpec {
    let clamped = min(6, max(1, level))
    let token: NSFont =
      switch clamped {
      case 1: Theme.Typography.harnessMdH1
      case 2: Theme.Typography.harnessMdH2
      case 3: Theme.Typography.harnessMdH3
      case 4: Theme.Typography.harnessMdH4
      case 5: Theme.Typography.harnessMdH5
      default: Theme.Typography.harnessMdH6
      }
    let font = textMetrics.nsFont(token)
    let tracking = clamped <= 4 ? font.pointSize * Theme.Typography.harnessMdHeadingTrackingEm : 0
    let ruleBottomPad: CGFloat =
      switch clamped {
      case 1: Theme.Layout.harnessMdH1RulePadBottom
      case 2: Theme.Layout.harnessMdH2RulePadBottom
      default: 0
      }
    return HeadingSpec(
      font: font, tracking: tracking, hasRule: clamped <= 2,
      ruleBottomPad: textMetrics.length(ruleBottomPad))
  }

  /// 隣接する 2 ブロック間の縦余白（CSS の `max(previous.bottom, next.top)` に準拠）。
  static func gap(
    after previous: HarnessMarkdownBlock,
    before next: HarnessMarkdownBlock,
    inTightList: Bool,
    inListItem: Bool,
    textMetrics: HarnessTextMetrics
  ) -> CGFloat {
    let prevBottom = bottomMargin(of: previous, inTightList: inTightList, inListItem: inListItem)
    let nextTop = topMargin(of: next, after: previous, inListItem: inListItem)
    return textMetrics.length(max(prevBottom, nextTop))
  }

  private static func topMargin(
    of block: HarnessMarkdownBlock,
    after previous: HarnessMarkdownBlock,
    inListItem: Bool
  ) -> CGFloat {
    switch block {
    case .heading(let level, _):
      if case .heading = previous {
        return Theme.Layout.harnessMdHeadingAdjacentTop
      }
      return headingTopMargin(level: level)
    case .paragraph:
      return 0
    case .list:
      if case .heading = previous { return 0 }
      return inListItem ? Theme.Layout.harnessMdNestedListTop : Theme.Layout.harnessMdBlockTop
    case .codeBlock, .table, .blockQuote:
      return Theme.Layout.harnessMdBlockTop
    case .thematicBreak:
      return Theme.Layout.harnessMdHrGap
    }
  }

  private static func bottomMargin(
    of block: HarnessMarkdownBlock,
    inTightList: Bool,
    inListItem: Bool
  ) -> CGFloat {
    switch block {
    case .heading(let level, _):
      return headingBottomMargin(level: level)
    case .paragraph:
      return inTightList ? 0 : Theme.Layout.harnessMdParaBottom
    case .list:
      return inListItem ? Theme.Layout.harnessMdNestedListBottom : Theme.Layout.harnessMdBlockBottom
    case .codeBlock, .table, .blockQuote:
      return Theme.Layout.harnessMdBlockBottom
    case .thematicBreak:
      return Theme.Layout.harnessMdHrGap
    }
  }

  private static func headingTopMargin(level: Int) -> CGFloat {
    switch min(6, max(1, level)) {
    case 1: Theme.Layout.harnessMdH1Top
    case 2: Theme.Layout.harnessMdH2Top
    case 3: Theme.Layout.harnessMdH3Top
    case 4: Theme.Layout.harnessMdH4Top
    case 5: Theme.Layout.harnessMdH5Top
    default: Theme.Layout.harnessMdH6Top
    }
  }

  private static func headingBottomMargin(level: Int) -> CGFloat {
    switch min(6, max(1, level)) {
    case 1: Theme.Layout.harnessMdH1Bottom
    case 2: Theme.Layout.harnessMdH2Bottom
    case 3: Theme.Layout.harnessMdH3Bottom
    case 4: Theme.Layout.harnessMdH4Bottom
    case 5: Theme.Layout.harnessMdH5Bottom
    default: Theme.Layout.harnessMdH6Bottom
    }
  }
}
