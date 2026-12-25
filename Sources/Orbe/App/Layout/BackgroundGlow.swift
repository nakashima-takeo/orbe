import SwiftUI

struct BackgroundGlow: View {
  @Environment(\.chromeTranslucency) private var translucency
  @Environment(\.windowIsMain) private var windowIsMain

  var body: some View {
    GeometryReader { geo in
      ZStack {
        if !translucency.translucent { Color.theme.bgBase }
        if windowIsMain {
          glow(color: Theme.Glass.glowPrimary, rx: 1000, ry: 400)
            .position(x: geo.size.width * 0.2, y: -geo.size.height * 0.1)
          glow(color: Theme.Glass.glowSecondary, rx: 800, ry: 500)
            .position(x: geo.size.width, y: geo.size.height)
        }
      }
      .drawingGroup(opaque: !translucency.translucent, colorMode: .nonLinear)
    }
    .ignoresSafeArea()
    .allowsHitTesting(false)
  }

  private func glow(color: NSColor, rx: CGFloat, ry: CGFloat) -> some View {
    let base = Color(nsColor: color)
    return Ellipse()
      .fill(
        EllipticalGradient(
          colors: [base, base.opacity(0)],
          center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
      )
      .frame(width: rx * 2, height: ry * 2)
  }
}
