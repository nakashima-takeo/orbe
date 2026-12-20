import SwiftUI

extension MarkGlyphKind {
  /// 建築的 6 歯歯車の輪郭＋中心穴（viewBox 16×16・60° 回転対称）。
  static func gearPath(scale k: CGFloat) -> Path {
    let cx: CGFloat = 8
    let cy: CGFloat = 8
    let rIn: CGFloat = 4.78
    let rOut: CGFloat = 6.68
    let rHole: CGFloat = 2.45
    let tipStart = atan2(1.34 - cy, 7.48 - cx)
    let tipEnd = atan2(1.34 - cy, 8.52 - cx)
    let rootStart = atan2(3.57 - cy, 9.79 - cx)
    let rootEnd = atan2(3.57 - cy, 6.21 - cx) + .pi / 3
    let center = CGPoint(x: cx * k, y: cy * k)

    func rotated(_ x: CGFloat, _ y: CGFloat, by angle: CGFloat) -> CGPoint {
      let dx = x - cx
      let dy = y - cy
      let c = cos(angle)
      let s = sin(angle)
      return CGPoint(x: (cx + dx * c - dy * s) * k, y: (cy + dx * s + dy * c) * k)
    }

    var path = Path()
    for i in 0..<6 {
      let a = CGFloat(i) * (.pi / 3)
      if i == 0 {
        path.move(to: rotated(6.21, 3.57, by: a))
      }
      path.addQuadCurve(to: rotated(6.83, 2.78, by: a), control: rotated(6.78, 3.38, by: a))
      path.addLine(to: rotated(6.89, 1.95, by: a))
      path.addQuadCurve(to: rotated(7.48, 1.34, by: a), control: rotated(6.93, 1.41, by: a))
      path.addArc(
        center: center, radius: rOut * k,
        startAngle: .radians(Double(tipStart + a)),
        endAngle: .radians(Double(tipEnd + a)),
        clockwise: false)
      path.addQuadCurve(to: rotated(9.11, 1.95, by: a), control: rotated(9.07, 1.41, by: a))
      path.addLine(to: rotated(9.17, 2.78, by: a))
      path.addQuadCurve(to: rotated(9.79, 3.57, by: a), control: rotated(9.22, 3.38, by: a))
      path.addArc(
        center: center, radius: rIn * k,
        startAngle: .radians(Double(rootStart + a)),
        endAngle: .radians(Double(rootEnd + a)),
        clockwise: false)
    }
    path.closeSubpath()
    path.addEllipse(
      in: CGRect(
        x: (cx - rHole) * k, y: (cy - rHole) * k, width: rHole * 2 * k, height: rHole * 2 * k))
    return path
  }
}

/// 建築的 6 歯歯車の図形（viewBox 16×16）。`GearGlyph` が塗り層・線層の両方で共有する。
struct GearShape: Shape {
  func path(in rect: CGRect) -> Path {
    let k = min(rect.width, rect.height) / 16
    return MarkGlyphKind.gearPath(scale: k)
  }
}

/// 建築的 6 歯デュオトーン歯車。`fillOpacity` で内部の透過塗りを制御する（既定 0.15・ホバー 0.27）。
struct GearGlyph: View {
  let size: CGFloat
  let color: Color
  var fillOpacity: Double = 0.15

  var body: some View {
    let strokeWidth = MarkGlyphKind.gear.lineWidth * (size / 16)
    ZStack {
      GearShape()
        .fill(color, style: FillStyle(eoFill: true))
        .opacity(fillOpacity)
      GearShape()
        .stroke(
          color,
          style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round))
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}
