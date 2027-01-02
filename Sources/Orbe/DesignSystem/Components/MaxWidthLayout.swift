import SwiftUI

struct MaxWidthLayout: Layout {
  let maxWidth: CGFloat

  func sizeThatFits(
    proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) -> CGSize {
    guard let subview = subviews.first else { return .zero }
    let cap = proposal.width.map { min($0, maxWidth) } ?? maxWidth
    return subview.sizeThatFits(ProposedViewSize(width: cap, height: proposal.height))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard let subview = subviews.first else { return }
    subview.place(
      at: bounds.origin,
      proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
  }
}
