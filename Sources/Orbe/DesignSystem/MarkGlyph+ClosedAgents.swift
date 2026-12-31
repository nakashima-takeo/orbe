import SwiftUI

extension MarkGlyphKind {
  static func folderWithFlapPath(scale k: CGFloat) -> Path {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(1.35, 2.55))
    path.addQuadCurve(to: p(2.55, 1.35), control: p(1.35, 1.35))
    path.addLine(to: p(3.3, 1.35))
    path.addCurve(to: p(5.35, 2.15), control1: p(4.3, 1.35), control2: p(4.3, 2.15))
    path.addLine(to: p(9.4, 2.15))
    path.addQuadCurve(to: p(10.6, 3.35), control: p(10.6, 2.15))
    path.addLine(to: p(10.6, 7.5))
    path.addQuadCurve(to: p(9.4, 8.7), control: p(10.6, 8.7))
    path.addLine(to: p(2.55, 8.7))
    path.addQuadCurve(to: p(1.35, 7.5), control: p(1.35, 8.7))
    path.closeSubpath()
    path.move(to: p(2.6, 3.55))
    path.addLine(to: p(9.4, 3.55))
    return path
  }

  static func bubblePath(scale k: CGFloat) -> Path {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(3.1, 0.85))
    path.addLine(to: p(8, 0.85))
    path.addQuadCurve(to: p(9.8, 2.65), control: p(9.8, 0.85))
    path.addLine(to: p(9.8, 5.35))
    path.addQuadCurve(to: p(8, 7.15), control: p(9.8, 7.15))
    path.addLine(to: p(5.5, 7.15))
    path.addLine(to: p(3.45, 8.85))
    path.addLine(to: p(3.45, 7.15))
    path.addLine(to: p(3.1, 7.15))
    path.addQuadCurve(to: p(1.3, 5.35), control: p(1.3, 7.15))
    path.addLine(to: p(1.3, 2.65))
    path.addQuadCurve(to: p(3.1, 0.85), control: p(1.3, 0.85))
    path.closeSubpath()
    return path
  }
}
