import SwiftUI

struct HomeScreenLayout: Layout {
  enum Slot: LayoutValueKey {
    case top
    case middle
    case bottom

    static let defaultValue = Slot.middle
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let proposal = ProposedViewSize(width: bounds.width, height: nil)
    func height(_ slot: Slot) -> CGFloat {
      subviews.filter { $0[Slot.self] == slot }
        .reduce(0) { $0 + $1.sizeThatFits(proposal).height }
    }
    func place(_ slot: Slot, from minY: CGFloat) {
      var y = minY
      for subview in subviews where subview[Slot.self] == slot {
        let size = subview.sizeThatFits(proposal)
        subview.place(
          at: CGPoint(x: bounds.midX, y: y), anchor: .top, proposal: ProposedViewSize(size))
        y += size.height
      }
    }
    let area = (
      minY: bounds.minY + height(.top), maxY: bounds.maxY - height(.bottom)
    )
    let middle = height(.middle)
    let share = Theme.Layout.homeTopSpaceShare
    let oneLineTips = Theme.Layout.homeTipsMinHeight + Theme.Layout.homeTipsBottomGap
    let space = bounds.maxY - oneLineTips - area.minY - middle
    let y = min(area.minY + max(0, space) * share, area.maxY - middle)
    place(.top, from: bounds.minY)
    place(.middle, from: max(area.minY, y))
    place(.bottom, from: area.maxY)
  }
}
