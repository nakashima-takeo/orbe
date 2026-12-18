import SwiftUI

/// ハーネスのカード直結ポップオーバー 4 種をウィンドウへ重ねる層。透明な幕（外側クリックで閉じる）と、
/// アンカー（ウィンドウ座標のカード外枠・トリガー）から `HarnessPopoverLayout` で決めた位置の器を描く。
/// `.above` は下端をカード（Usage はフッター帯）の直上に吸着させ、絞り込みで縮んでも浮かない。
struct HarnessAnchoredPopoverOverlay<Content: View>: View {
  let kind: HarnessPopoverAnchorKind
  let anchor: HarnessPopoverAnchorGeometry?
  let topSafeInset: CGFloat
  /// アンカー未取得時の仮置きの配置（画面側の配置と揃える）。
  var fallbackPlacement: HarnessPopoverPlacement = .above
  let onDismiss: () -> Void
  /// 器の中身。引数は器に許す最大の高さ。
  @ViewBuilder let content: (CGFloat) -> Content

  var body: some View {
    GeometryReader { proxy in
      let geometry =
        anchor
        ?? HarnessPopoverLayout.fallbackAnchor(windowSize: proxy.size, placement: fallbackPlacement)
      let frame = HarnessPopoverLayout.compute(
        kind: kind, anchor: geometry, windowSize: proxy.size, topSafeInset: topSafeInset)
      ZStack(alignment: .topLeading) {
        Color.clear
          .contentShape(Rectangle())
          .onTapGesture { onDismiss() }
        GlassPanel(level: .popup, cornerRadius: Theme.Layout.harnessPopoverRadius) {
          content(frame.maxHeight)
        }
        .frame(width: frame.width)
        .frame(
          width: frame.width, height: frame.maxHeight,
          alignment: frame.placement == .above ? .bottom : .top
        )
        .offset(x: frame.x, y: frame.frameMinY)
      }
    }
    .ignoresSafeArea()
  }
}
