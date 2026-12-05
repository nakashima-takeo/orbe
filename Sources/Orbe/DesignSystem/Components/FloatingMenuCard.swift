import SwiftUI

extension View {
  /// 浮くメニューの器（地・影・縁・角丸）。タスク画面の絞り込みのメニューとボードのサブメニュー「通知」が使う。
  func floatingMenuCard() -> some View {
    background(
      RoundedRectangle(cornerRadius: Theme.Radius.row).fill(Color.theme.bgBase)
        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
    )
    .overlay(
      RoundedRectangle(cornerRadius: Theme.Radius.row)
        .strokeBorder(Color.theme.surface2, lineWidth: Theme.Stroke.hairline))
  }
}

/// 浮くメニューを置く Layout。子を本来の大きさで `origin` に置き、器の端から余白 8 を保てなければ収まるまで内側へずらす。
/// 器はメニューを重ねる層の全面。ボードのサブメニュー「通知」とタブ追加メニューが使う。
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
