import SwiftUI

/// Home の画面の、Orbe の印とその背後の光。
struct HomeMarkView: View {
  var body: some View {
    // 字形は外枠の 30/32 の円なので、円の直径を印の大きさに合わせる。
    OrbeMarkGlyph(size: Theme.Layout.homeMarkSize * 32 / 30, color: Color.theme.textPrimary)
      .frame(width: Theme.Layout.homeMarkSize, height: Theme.Layout.homeMarkSize)
      .background(alignment: .top) {
        let glow = Color(nsColor: Theme.Glass.glowPrimary)
        Ellipse()
          .fill(
            EllipticalGradient(
              colors: [glow, glow.opacity(0)], center: .center, startRadiusFraction: 0,
              endRadiusFraction: 0.5)
          )
          .frame(
            width: Theme.Layout.homeGlowSize.width, height: Theme.Layout.homeGlowSize.height
          )
          .drawingGroup(colorMode: .nonLinear)
          .offset(y: -Theme.Layout.homeGlowRise)
      }
      .accessibilityHidden(true)
      .allowsHitTesting(false)
  }
}

/// Home から会話の画面へ移る間、Home での位置で消える印と tips。
struct HomeLeavingBackdrop: View {
  let home: HomeScreenModel
  let card: CGRect

  @State private var opacity = 1.0

  var body: some View {
    ZStack(alignment: .bottom) {
      HomeMarkView()
        .position(
          x: card.midX,
          y: card.minY - Theme.Layout.homeMarkBottomGap - Theme.Layout.homeMarkSize / 2)
      HomeTipLine(tip: home.tip).homeTipsPlacement()
    }
    .opacity(home.heldExitElapsed.map { HomeExitMotion(elapsed: $0).backdropOpacity } ?? opacity)
    .onAppear {
      withAnimation(.linear(duration: Theme.Motion.homeBackdropFade)) { opacity = 0 }
    }
  }
}
