import SwiftUI

extension MarkGlyphKind {
  static func addReturnKey(to path: inout Path, scale k: CGFloat) {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    path.move(to: p(10.5, 1.5))
    path.addLine(to: p(10.5, 5.1))
    path.addArc(
      center: p(9.1, 5.1), radius: 1.4 * k,
      startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
    path.addLine(to: p(1.8, 6.5))
    path.move(to: p(4.3, 4))
    path.addLine(to: p(1.8, 6.5))
    path.addLine(to: p(4.3, 9))
  }
}
