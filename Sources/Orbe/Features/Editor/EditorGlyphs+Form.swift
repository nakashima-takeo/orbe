import SwiftUI

extension EditorGlyphs {
  static let codeForm = Glyph(viewBox: 16, stroke: 1.5) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(5.5, 4))
    path.addLine(to: p(1.5, 8))
    path.addLine(to: p(5.5, 12))
    path.move(to: p(10.5, 4))
    path.addLine(to: p(14.5, 8))
    path.addLine(to: p(10.5, 12))
    return [(path, 1)]
  }

  static let renderedForm = Glyph(viewBox: 16, stroke: 1.4) { k in
    var lines = Path()
    for (y, width) in [(6.9, 12.0), (9.9, 12.0), (12.9, 8.0)] {
      lines.move(to: CGPoint(x: 2 * k, y: y * k))
      lines.addLine(to: CGPoint(x: (2 + width) * k, y: y * k))
    }
    for y in [2.6, 3.8] {
      lines.move(to: CGPoint(x: 2 * k, y: y * k))
      lines.addLine(to: CGPoint(x: 9 * k, y: y * k))
    }
    return [(lines, 1)]
  }
}
