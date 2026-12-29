import SwiftUI

extension EditorGlyphs {
  static let viewAsList = Glyph(viewBox: 16, stroke: 1.3) { k in
    var path = Path()
    for y in [4, 8, 12] as [CGFloat] {
      path.move(to: CGPoint(x: 3 * k, y: y * k))
      path.addLine(to: CGPoint(x: 13 * k, y: y * k))
    }
    return [(path, 1)]
  }

  static let comment = Glyph(viewBox: 16, stroke: 1.4) { k in
    var path = Path()
    let points: [(CGFloat, CGFloat)] = [
      (2.5, 3.5), (13.5, 3.5), (13.5, 10.5), (7.5, 10.5), (5, 13), (5, 10.5), (2.5, 10.5),
    ]
    path.move(to: CGPoint(x: points[0].0 * k, y: points[0].1 * k))
    for (x, y) in points.dropFirst() { path.addLine(to: CGPoint(x: x * k, y: y * k)) }
    path.closeSubpath()
    return [(path, 1)]
  }

  static let requestChanges = Glyph(viewBox: 16, stroke: 1.4) { k in
    var path = Path()
    for (from, to) in [((8, 2.5), (8, 7.5)), ((5.5, 5), (10.5, 5)), ((5.5, 11.5), (10.5, 11.5))]
      as [((CGFloat, CGFloat), (CGFloat, CGFloat))]
    {
      path.move(to: CGPoint(x: from.0 * k, y: from.1 * k))
      path.addLine(to: CGPoint(x: to.0 * k, y: to.1 * k))
    }
    return [(path, 1)]
  }

  static let overview = Glyph(viewBox: 16, stroke: 1.4) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(4, 2.5))
    path.addLine(to: p(9.5, 2.5))
    path.addLine(to: p(12, 5))
    path.addLine(to: p(12, 13.5))
    path.addLine(to: p(4, 13.5))
    path.closeSubpath()
    for y in [7.5, 10] as [CGFloat] {
      path.move(to: p(6, y))
      path.addLine(to: p(10, y))
    }
    return [(path, 1)]
  }

  static let eye = Glyph(viewBox: 16, stroke: 1.4) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(2, 8))
    path.addCurve(to: p(8, 4), control1: p(2, 8), control2: p(4.2, 4))
    path.addCurve(to: p(14, 8), control1: p(11.8, 4), control2: p(14, 8))
    path.addCurve(to: p(8, 12), control1: p(14, 8), control2: p(11.8, 12))
    path.addCurve(to: p(2, 8), control1: p(4.2, 12), control2: p(2, 8))
    path.closeSubpath()
    path.addEllipse(in: CGRect(x: 6.4 * k, y: 6.4 * k, width: 3.2 * k, height: 3.2 * k))
    return [(path, 1)]
  }

  static let prBranch = Glyph(viewBox: 16, stroke: 1.4) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(5, 2.5))
    path.addLine(to: p(5, 13.5))
    path.move(to: p(11, 4.5))
    path.addCurve(to: p(5, 10.5), control1: p(11, 8.5), control2: p(5, 7))
    return [(path, 1)]
  }

  static let changesRequestedStatus = Glyph(viewBox: 16, stroke: 2, parts: requestChanges.parts)
  static let checksFailed = Glyph(viewBox: 16, stroke: 2, parts: close.parts)
  static let checksRunning = Glyph(viewBox: 16, stroke: 2) { k in
    var path = Path()
    path.addArc(
      center: CGPoint(x: 8 * k, y: 8 * k), radius: 6 * k, startAngle: .degrees(-90),
      endAngle: .degrees(0), clockwise: true)
    return [(path, 1)]
  }

  static let checkedOut = Glyph(viewBox: 16, stroke: 2) { k in
    var path = Path()
    path.move(to: CGPoint(x: 3.5 * k, y: 8.5 * k))
    path.addLine(to: CGPoint(x: 6.5 * k, y: 11.5 * k))
    path.addLine(to: CGPoint(x: 12.5 * k, y: 4.5 * k))
    return [(path, 1)]
  }
}
