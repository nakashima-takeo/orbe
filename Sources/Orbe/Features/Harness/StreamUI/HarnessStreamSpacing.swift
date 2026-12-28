import CoreGraphics

enum HarnessStreamSpacing {
  private enum Element {
    case userTurn
    case answer
    case row(isFilled: Bool)
    case caption
    case handoff

    init(_ item: HarnessStreamItem) {
      self =
        switch item.kind {
        case .userTurn: .userTurn
        case .assistantMessage: .answer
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
    Dictionary(
      uniqueKeysWithValues: zip(items, items.dropFirst()).map { item, next in
        (item.id, textMetrics.length(gap(after: Element(item), before: Element(next))))
      })
  }

  static func liveStatusTopGap(
    after last: HarnessStreamItem?, textMetrics: HarnessTextMetrics
  ) -> CGFloat {
    last.map { textMetrics.length(gap(after: Element($0), before: .caption)) } ?? 0
  }

  private static func gap(after previous: Element, before next: Element) -> CGFloat {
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
    case (.answer, .row), (.answer, .caption), (.row, .caption):
      Theme.Layout.harnessStreamRowLead
    }
  }
}
