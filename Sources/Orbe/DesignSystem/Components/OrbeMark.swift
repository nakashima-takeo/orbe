import SwiftUI

struct OrbeMarkGlyph: View {
  var size: CGFloat
  var color: Color

  var body: some View {
    OrbeMarkShape()
      .fill(color, style: FillStyle(eoFill: true))
      .frame(width: size, height: size)
  }
}

struct OrbeMarkShape: Shape {
  func path(in rect: CGRect) -> Path {
    let k = rect.width / 32
    var path = Path()
    path.addEllipse(in: CGRect(x: 1 * k, y: 1 * k, width: 30 * k, height: 30 * k))
    path.move(to: CGPoint(x: 16 * k, y: 4.223 * k))
    path.addArc(
      center: CGPoint(x: 16 * k, y: 16 * k), radius: 11.777 * k,
      startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
    path.closeSubpath()
    return path
  }
}

#if DEBUG
  #Preview("OrbeMarkGlyph") {
    HStack(spacing: Theme.Space.span) {
      OrbeMarkGlyph(size: 15, color: Color.theme.textPrimary)
      OrbeMarkGlyph(size: 24, color: Color.theme.textPrimary)
      OrbeMarkGlyph(size: 48, color: Color.theme.textPrimary)
    }
    .padding(Theme.Space.phrase)
    .background(Color.theme.bgBase)
  }
#endif
