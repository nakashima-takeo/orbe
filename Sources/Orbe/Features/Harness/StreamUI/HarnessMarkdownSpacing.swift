import AppKit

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

  static func gap(
    after previous: HarnessMarkdownBlock,
    before next: HarnessMarkdownBlock,
    inListItem: Bool,
    textMetrics: HarnessTextMetrics
  ) -> CGFloat {
    textMetrics.length(standardGap(after: previous, before: next, inListItem: inListItem))
  }

  static func listItemGap(
    after previous: HarnessMarkdownListItem,
    before next: HarnessMarkdownListItem,
    isTight: Bool,
    textMetrics: HarnessTextMetrics
  ) -> CGFloat {
    textMetrics.length(
      isTight && isTextOnly(previous) && isTextOnly(next)
        ? Theme.Layout.harnessMdListTightGap : Theme.Layout.harnessMdBlockGap)
  }

  private static func isTextOnly(_ item: HarnessMarkdownListItem) -> Bool {
    var hasParagraph = false
    for block in item.blocks {
      switch block {
      case .paragraph:
        guard !hasParagraph else { return false }
        hasParagraph = true
      case .list(let nested):
        guard nested.isTight, nested.items.allSatisfy(isTextOnly) else { return false }
      case .heading, .codeBlock, .table, .blockQuote, .thematicBreak:
        return false
      }
    }
    return true
  }

  private static func standardGap(
    after previous: HarnessMarkdownBlock,
    before next: HarnessMarkdownBlock,
    inListItem: Bool
  ) -> CGFloat {
    switch (previous, next) {
    case (.thematicBreak, _), (_, .thematicBreak):
      Theme.Layout.harnessMdHrGap
    case (.heading, .heading):
      Theme.Layout.harnessMdHeadingAdjacentTop
    case (.heading(let level, _), _):
      headingBottomMargin(level: level)
    case (_, .heading(let level, _)):
      headingTopMargin(level: level)
    case (.paragraph, .list), (.paragraph, .codeBlock), (.paragraph, .table),
      (.paragraph, .blockQuote):
      inListItem ? Theme.Layout.harnessMdListTightGap : Theme.Layout.harnessMdSubordinateLead
    default:
      inListItem ? Theme.Layout.harnessMdListItemBlockGap : Theme.Layout.harnessMdBlockGap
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
