import SwiftUI

struct Glow: View {
  let color: Color
  var edge: Color?
  let radii: CGSize
  let reach: CGFloat

  var body: some View {
    EllipticalGradient(
      colors: [color, edge ?? color.opacity(0)], startRadiusFraction: 0,
      endRadiusFraction: reach / 2
    )
    .frame(width: radii.width * 2, height: radii.height * 2)
  }
}

struct Backdrop: View {
  var body: some View {
    GeometryReader { proxy in
      ZStack {
        Palette.base
        Glow(
          color: Palette.working.opacity(0.08), radii: CGSize(width: 380, height: 240), reach: 0.7
        )
        .position(x: proxy.size.width, y: 0)
        Glow(
          color: Palette.accent.opacity(0.16), radii: CGSize(width: 420, height: 260), reach: 0.72
        )
        .position(x: proxy.size.width * 0.12, y: proxy.size.height * -0.04)
      }
    }
    .clipped()
    .ignoresSafeArea()
    .accessibilityHidden(true)
  }
}
