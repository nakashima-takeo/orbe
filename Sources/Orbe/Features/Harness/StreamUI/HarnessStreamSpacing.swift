import CoreGraphics

enum HarnessStreamSpacing {
  private enum Element {
    case userTurn
    case answer(endsWithFrame: Bool)
    case row(isFilled: Bool)
    case caption
    case handoff

    init(_ item: HarnessStreamItem) {
      self =
        switch item.kind {
        case .userTurn: .userTurn
        case .assistantMessage(let blocks, _):
          .answer(endsWithFrame: HarnessMarkdownSpacing.endsWithFrame(blocks))
        case .log(let log): .row(isFilled: log.isWarningEmphasis)
        case .workGroup: .row(isFilled: false)
        case .turnMeta: .caption
        case .parentHandoff: .handoff
        }
    }
  }

  static func bottomGaps(
    of items: [HarnessStreamItem], textMetrics: HarnessTextMetrics
  ) -> [String: CGFloat] {
    var gaps: [String: CGFloat] = [:]
    gaps.reserveCapacity(items.count)
    let elements = items.map(Element.init)
    for index in items.indices {
      let next = index + 1 < elements.count ? elements[index + 1] : nil
      gaps[items[index].id] =
        next.map { gap(after: elements[index], before: $0, textMetrics: textMetrics) } ?? 0
    }
    return gaps
  }

  static func liveStatusTopGap(
    after last: HarnessStreamItem?, textMetrics: HarnessTextMetrics
  ) -> CGFloat {
    gap(after: last.map(Element.init), before: .caption, textMetrics: textMetrics)
  }

  static func bottomPad(textMetrics: HarnessTextMetrics) -> CGFloat {
    max(
      Theme.Layout.harnessStreamPadBottom,
      textMetrics.length(Theme.Layout.harnessAssistantCopyOverhang))
  }

  private static func gap(
    after previous: Element?, before next: Element, textMetrics: HarnessTextMetrics
  ) -> CGFloat {
    guard let previous else { return 0 }
    return textMetrics.length(standardGap(after: previous, before: next))
  }

  private static func standardGap(after previous: Element, before next: Element) -> CGFloat {
    switch (previous, next) {
    case (.handoff, _), (_, .handoff):
      Theme.Layout.harnessHandoffGap
    case (_, .userTurn):
      Theme.Layout.harnessTurnTopGap
    case (.userTurn, _), (.caption, _), (.answer, .answer):
      Theme.Layout.harnessStreamItemGap
    case (.row, .answer):
      Theme.Layout.harnessStreamRowTrail
    case (.row(let isPreviousFilled), .row(let isNextFilled)):
      isPreviousFilled || isNextFilled ? Theme.Space.tick : 0
    case (.answer(let endsWithFrame), .row), (.answer(let endsWithFrame), .caption):
      Theme.Layout.harnessStreamRowLead + (endsWithFrame ? Theme.Layout.harnessMdFrameOffset : 0)
    case (.row, .caption):
      Theme.Layout.harnessStreamRowLead
    }
  }
}
