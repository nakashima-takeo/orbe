import SwiftUI

/// 浮くメニューを置く Layout。子を本来の大きさで `origin` に置き、器の端から余白 8 を保てなければ収まるまで内側へずらす。
/// 器はメニューを重ねる層の全面。
struct FloatingMenuPlacement: Layout {
  let origin: CGPoint

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions()
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let margin = Theme.Space.step
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      let x = max(
        bounds.minX + margin, min(bounds.minX + origin.x, bounds.maxX - margin - size.width))
      let y = max(
        bounds.minY + margin, min(bounds.minY + origin.y, bounds.maxY - margin - size.height))
      subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
    }
  }
}
