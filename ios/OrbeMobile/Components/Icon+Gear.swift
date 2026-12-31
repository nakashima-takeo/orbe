import SwiftUI

extension Icon.Drawing {
  static let gear = Self(box: 16, lineWidth: 1.25, path: gearPath)

  private static let gearPath = Path { path in
    let center = CGPoint(x: 8, y: 8)
    let tooth = Angle.degrees(60)

    func rotated(_ x: CGFloat, _ y: CGFloat, _ index: Int) -> CGPoint {
      CGPoint(x: x, y: y).applying(
        CGAffineTransform(translationX: center.x, y: center.y)
          .rotated(by: tooth.radians * CGFloat(index))
          .translatedBy(x: -center.x, y: -center.y))
    }

    func angle(_ point: CGPoint) -> Angle {
      .radians(atan2(point.y - center.y, point.x - center.x))
    }

    path.move(to: rotated(6.21, 3.57, 0))
    for index in 0..<6 {
      path.addQuadCurve(to: rotated(6.83, 2.78, index), control: rotated(6.78, 3.38, index))
      path.addLine(to: rotated(6.89, 1.95, index))
      path.addQuadCurve(to: rotated(7.48, 1.34, index), control: rotated(6.93, 1.41, index))
      path.addArc(
        center: center, radius: 6.68, startAngle: angle(rotated(7.48, 1.34, index)),
        endAngle: angle(rotated(8.52, 1.34, index)), clockwise: false)
      path.addQuadCurve(to: rotated(9.11, 1.95, index), control: rotated(9.07, 1.41, index))
      path.addLine(to: rotated(9.17, 2.78, index))
      path.addQuadCurve(to: rotated(9.79, 3.57, index), control: rotated(9.22, 3.38, index))
      path.addArc(
        center: center, radius: 4.78, startAngle: angle(rotated(9.79, 3.57, index)),
        endAngle: angle(rotated(6.21, 3.57, index + 1)), clockwise: false)
    }
    path.closeSubpath()
    path.addEllipse(in: CGRect(x: 5.55, y: 5.55, width: 4.9, height: 4.9))
  }
}
