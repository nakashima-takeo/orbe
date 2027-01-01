import SwiftUI

extension Icon.Drawing {
  static let forward = Self(
    box: 14, lineWidth: 1.6, path: Path(lines: [[(5.2, 3), (9.2, 7), (5.2, 11)]]))
  static let folder = Self(
    box: 16, lineWidth: 1.4,
    path: Path { path in
      path.move(to: CGPoint(x: 2, y: 8))
      path.addArc(
        tangent1End: CGPoint(x: 2, y: 3.4), tangent2End: CGPoint(x: 6.2, y: 3.4), radius: 1.2)
      path.addLine(to: CGPoint(x: 6.2, y: 3.4))
      path.addLine(to: CGPoint(x: 7.8, y: 5.1))
      path.addArc(
        tangent1End: CGPoint(x: 14, y: 5.1), tangent2End: CGPoint(x: 14, y: 12.8), radius: 1.2)
      path.addArc(
        tangent1End: CGPoint(x: 14, y: 12.8), tangent2End: CGPoint(x: 2, y: 12.8), radius: 1.2)
      path.addArc(
        tangent1End: CGPoint(x: 2, y: 12.8), tangent2End: CGPoint(x: 2, y: 8), radius: 1.2)
      path.closeSubpath()
    })
  static let branch = Self(
    box: 16, lineWidth: 1.5,
    path: Path { path in
      path.addCircle(4.5, 3.5, radius: 1.75)
      path.addCircle(4.5, 12.5, radius: 1.75)
      path.addCircle(11.5, 5.5, radius: 1.75)
      path.addPath(Path(lines: [[(4.5, 5.25), (4.5, 10.75)]]))
      path.move(to: CGPoint(x: 11.5, y: 7.25))
      path.addCurve(
        to: CGPoint(x: 4.5, y: 10.5), control1: CGPoint(x: 11.5, y: 9.75),
        control2: CGPoint(x: 9.5, y: 10.5))
    })
  static let issue = Self(
    box: 16, lineWidth: 1.5,
    path: Path { path in
      path.addCircle(8, 8, radius: 5.5)
      path.addCircle(8, 8, radius: 0.7)
    })
  static let pullRequest = Self(
    box: 16, lineWidth: 1.4,
    path: Path { path in
      path.addCircle(4.5, 3.5, radius: 1.6)
      path.addCircle(4.5, 12.5, radius: 1.6)
      path.addCircle(11.5, 12.5, radius: 1.6)
      path.addPath(
        Path(lines: [[(4.5, 5.1), (4.5, 10.9)], [(9.4, 2.3), (7.8, 3.8), (9.4, 5.3)]]))
      path.move(to: CGPoint(x: 11.5, y: 10.9))
      path.addArc(
        tangent1End: CGPoint(x: 11.5, y: 3.8), tangent2End: CGPoint(x: 8, y: 3.8), radius: 2.4)
      path.addLine(to: CGPoint(x: 8, y: 3.8))
    })
}

extension Path {
  fileprivate mutating func addCircle(_ x: CGFloat, _ y: CGFloat, radius: CGFloat) {
    addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
  }
}
