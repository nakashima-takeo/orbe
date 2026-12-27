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

  static func listItemTopGaps(
    of list: HarnessMarkdownList, textMetrics: HarnessTextMetrics
  ) -> [CGFloat] {
    guard !list.items.isEmpty else { return [] }
    let isCompact = isCompactList(list)
    return list.items.indices.map { index in
      index > 0
        ? textMetrics.length(
          listItemStandardGap(after: list.items[index - 1], isCompact: isCompact))
        : 0
    }
  }

  static func endsWithFrame(_ blocks: [HarnessMarkdownBlock]) -> Bool {
    guard let last = blocks.last else { return false }
    if case .list(let list) = last { return endsWithFrame(list.items.last?.blocks ?? []) }
    return isFrame(last)
  }

  private static func isCompactList(_ list: HarnessMarkdownList) -> Bool {
    list.isTight && !list.items.contains { hasWideInnerBreak(in: $0.blocks) }
  }

  private static func listItemStandardGap(
    after previous: HarnessMarkdownListItem, isCompact: Bool
  ) -> CGFloat {
    isCompact && !endsWithFrame(previous.blocks)
      ? Theme.Layout.harnessMdListTightGap
      : Theme.Layout.harnessMdBlockGap
  }

  private static func hasWideInnerBreak(in blocks: [HarnessMarkdownBlock]) -> Bool {
    for index in blocks.indices {
      if index > 0,
        standardGap(after: blocks[index - 1], before: blocks[index], inListItem: true)
          > Theme.Layout.harnessMdListTightGap
      {
        return true
      }
      if case .list(let nested) = blocks[index], hasWideBreak(in: nested) {
        return true
      }
    }
    return false
  }

  private static func hasWideBreak(in list: HarnessMarkdownList) -> Bool {
    if list.items.contains(where: { hasWideInnerBreak(in: $0.blocks) }) {
      return true
    }
    guard list.items.count > 1 else { return false }
    return list.items.dropLast().contains {
      listItemStandardGap(after: $0, isCompact: list.isTight) > Theme.Layout.harnessMdListTightGap
    }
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
      headingBottomMargin(level: level) + (isFrame(next) ? Theme.Layout.harnessMdFrameOffset : 0)
    case (_, .heading(let level, _)):
      headingTopMargin(level: level)
    case (.paragraph, .list):
      inListItem ? Theme.Layout.harnessMdListTightGap : Theme.Layout.harnessMdListLead
    case (.paragraph, _) where isFrame(next):
      inListItem ? Theme.Layout.harnessMdListTightGap : Theme.Layout.harnessMdFrameLead
    default:
      inListItem ? Theme.Layout.harnessMdListItemBlockGap : Theme.Layout.harnessMdBlockGap
    }
  }

  private static func isFrame(_ block: HarnessMarkdownBlock) -> Bool {
    switch block {
    case .codeBlock, .table, .blockQuote: true
    case .heading, .paragraph, .list, .thematicBreak: false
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
