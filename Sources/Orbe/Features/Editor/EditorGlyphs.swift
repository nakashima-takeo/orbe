import SwiftUI

enum EditorGlyphs {
  struct Glyph {
    let viewBox: CGFloat
    let stroke: CGFloat
    var fills = false
    var rounded = false
    let parts: (CGFloat) -> [(path: Path, opacity: Double)]
  }

  static let sidebarToggle = Glyph(viewBox: 16, stroke: 1.4) { k in
    var path = Path(CGRect(x: 2.5 * k, y: 3.5 * k, width: 11 * k, height: 9 * k))
    path.move(to: CGPoint(x: 6 * k, y: 3.5 * k))
    path.addLine(to: CGPoint(x: 6 * k, y: 12.5 * k))
    return [(path, 1)]
  }

  static let optionKey = Glyph(viewBox: 16, stroke: 1.45) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(2.25, 3.5))
    path.addLine(to: p(6, 3.5))
    path.addLine(to: p(10.25, 12.5))
    path.addLine(to: p(13.75, 12.5))
    path.move(to: p(9.75, 3.5))
    path.addLine(to: p(13.75, 3.5))
    return [(path, 1)]
  }

  static let chevron = Glyph(viewBox: 16, stroke: 1.3) { k in [(chevronPath(k), 1)] }

  private static func chevronPath(_ k: CGFloat) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: 6 * k, y: 4.5 * k))
    path.addLine(to: CGPoint(x: 10 * k, y: 8 * k))
    path.addLine(to: CGPoint(x: 6 * k, y: 11.5 * k))
    return path
  }

  static let newFile = Glyph(viewBox: 16, stroke: 1.2) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(9.5, 2.5))
    path.addArc(tangent1End: p(4, 2.5), tangent2End: p(4, 12.5), radius: k)
    path.addArc(tangent1End: p(4, 13.5), tangent2End: p(11, 13.5), radius: k)
    path.addArc(tangent1End: p(12, 13.5), tangent2End: p(12, 5), radius: k)
    path.addLine(to: p(12, 5))
    path.closeSubpath()
    path.move(to: p(9.5, 2.5))
    path.addLine(to: p(9.5, 5))
    path.addLine(to: p(12, 5))
    path.move(to: p(8, 7.5))
    path.addLine(to: p(8, 10.5))
    path.move(to: p(6.5, 9))
    path.addLine(to: p(9.5, 9))
    return [(path, 1)]
  }

  static let newFolder = Glyph(viewBox: 16, stroke: 1.2) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(2.5, 4.5))
    path.addLine(to: p(6.5, 4.5))
    path.addLine(to: p(8, 6))
    path.addLine(to: p(13.5, 6))
    path.addArc(tangent1End: p(13.5, 13), tangent2End: p(2.5, 13), radius: k)
    path.addArc(tangent1End: p(2.5, 13), tangent2End: p(2.5, 4.5), radius: k)
    path.closeSubpath()
    path.move(to: p(8, 8.2))
    path.addLine(to: p(8, 10.8))
    path.move(to: p(6.7, 9.5))
    path.addLine(to: p(9.3, 9.5))
    return [(path, 1)]
  }

  static let collapseAll = Glyph(viewBox: 16, stroke: 1.2) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path(
      roundedRect: CGRect(x: 5.5 * k, y: 2.5 * k, width: 8 * k, height: 8 * k), cornerRadius: k)
    path.move(to: p(2.5, 5.5))
    path.addArc(tangent1End: p(2.5, 13.5), tangent2End: p(10.5, 13.5), radius: 2 * k)
    path.addLine(to: p(10.5, 13.5))
    path.move(to: p(7.5, 6.5))
    path.addLine(to: p(11.5, 6.5))
    return [(path, 1)]
  }

  static let expandAll = Glyph(viewBox: 16, stroke: 1.2) { k in
    var parts = collapseAll.parts(k)
    var plus = Path()
    plus.move(to: CGPoint(x: 9.5 * k, y: 4.5 * k))
    plus.addLine(to: CGPoint(x: 9.5 * k, y: 8.5 * k))
    parts.append((plus, 1))
    return parts
  }

  static let magnifier = Glyph(viewBox: 16, stroke: 1.4) { k in
    var path = Path(ellipseIn: CGRect(x: 3 * k, y: 3 * k, width: 8 * k, height: 8 * k))
    path.move(to: CGPoint(x: 10 * k, y: 10 * k))
    path.addLine(to: CGPoint(x: 13.5 * k, y: 13.5 * k))
    return [(path, 1)]
  }

  static let refresh = Glyph(viewBox: 16, stroke: 1.2) { k in
    var path = Path()
    path.addArc(
      center: CGPoint(x: 8 * k, y: 8 * k), radius: 5 * k, startAngle: .degrees(0),
      endAngle: .degrees(311.35), clockwise: false)
    path.move(to: CGPoint(x: 13 * k, y: 2.8 * k))
    path.addLine(to: CGPoint(x: 13 * k, y: 5.2 * k))
    path.addLine(to: CGPoint(x: 10.6 * k, y: 5.2 * k))
    return [(path, 1)]
  }
}

extension EditorGlyphs {
  static let check = Glyph(viewBox: 16, stroke: 1.3) { k in [(checkPath(k), 1)] }

  static let checkboxCheck = Glyph(viewBox: 16, stroke: 2.2) { k in [(checkPath(k), 1)] }

  private static func checkPath(_ k: CGFloat) -> Path {
    var path = Path()
    path.move(to: CGPoint(x: 3 * k, y: 8.5 * k))
    path.addLine(to: CGPoint(x: 6.2 * k, y: 11.5 * k))
    path.addLine(to: CGPoint(x: 13 * k, y: 4.5 * k))
    return path
  }

  static let more = Glyph(viewBox: 16, stroke: 0, fills: true) { k in
    var path = Path()
    for x in [3.5, 8, 12.5] as [CGFloat] {
      path.addEllipse(in: CGRect(x: (x - 1.2) * k, y: 6.8 * k, width: 2.4 * k, height: 2.4 * k))
    }
    return [(path, 1)]
  }

  static let chevronDown = Glyph(viewBox: 16, stroke: 1.5) { k in
    var path = Path()
    path.move(to: CGPoint(x: 4 * k, y: 6.5 * k))
    path.addLine(to: CGPoint(x: 8 * k, y: 10 * k))
    path.addLine(to: CGPoint(x: 12 * k, y: 6.5 * k))
    return [(path, 1)]
  }

  static let close = Glyph(viewBox: 16, stroke: 1.4) { k in
    var path = Path()
    path.move(to: CGPoint(x: 4 * k, y: 4 * k))
    path.addLine(to: CGPoint(x: 12 * k, y: 12 * k))
    path.move(to: CGPoint(x: 12 * k, y: 4 * k))
    path.addLine(to: CGPoint(x: 4 * k, y: 12 * k))
    return [(path, 1)]
  }

  static let returnKey = Glyph(viewBox: 16, stroke: 1.45) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(13, 3.25))
    path.addLine(to: p(13, 6.75))
    path.addArc(tangent1End: p(13, 8.75), tangent2End: p(11, 8.75), radius: 2 * k)
    path.addLine(to: p(3.25, 8.75))
    path.move(to: p(6.25, 5.75))
    path.addLine(to: p(3.25, 8.75))
    path.addLine(to: p(6.25, 11.75))
    return [(path, 1)]
  }

  static let arrowRight = Glyph(viewBox: 16, stroke: 1.45) { k in
    [(arrowPath(k, flipped: false), 1)]
  }
  static let arrowLeft = Glyph(viewBox: 16, stroke: 1.45) { k in [(arrowPath(k, flipped: true), 1)]
  }

  private static func arrowPath(_ k: CGFloat, flipped: Bool) -> Path {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      CGPoint(x: (flipped ? 16 - x : x) * k, y: y * k)
    }
    var path = Path()
    path.move(to: p(3, 8))
    path.addLine(to: p(12, 8))
    path.move(to: p(8.5, 4.5))
    path.addLine(to: p(12, 8))
    path.addLine(to: p(8.5, 11.5))
    return path
  }

  static let openFile = Glyph(viewBox: 16, stroke: 1.2) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(9, 2.5))
    path.addArc(tangent1End: p(4, 2.5), tangent2End: p(4, 12.5), radius: k)
    path.addArc(tangent1End: p(4, 13.5), tangent2End: p(11, 13.5), radius: k)
    path.addArc(tangent1End: p(12, 13.5), tangent2End: p(12, 7.5), radius: k)
    path.addLine(to: p(12, 7.5))
    path.move(to: p(8.5, 7.5))
    path.addLine(to: p(13, 3))
    path.move(to: p(10.2, 3))
    path.addLine(to: p(13, 3))
    path.addLine(to: p(13, 5.8))
    return [(path, 1)]
  }

  static let openExternal = Glyph(viewBox: 16, stroke: 1.25) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(9, 3))
    path.addLine(to: p(13, 3))
    path.addLine(to: p(13, 7))
    path.move(to: p(13, 3))
    path.addLine(to: p(7.5, 8.5))
    path.move(to: p(11, 9.5))
    path.addLine(to: p(11, 13))
    path.addLine(to: p(3, 13))
    path.addLine(to: p(3, 5))
    path.addLine(to: p(6.5, 5))
    return [(path, 1)]
  }

  static let discard = Glyph(viewBox: 16, stroke: 1.2) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(4.5, 6.5))
    path.addLine(to: p(10, 6.5))
    path.addArc(
      center: p(10, 9.5), radius: 3 * k, startAngle: .degrees(-90), endAngle: .degrees(90),
      clockwise: false)
    path.addLine(to: p(6.5, 12.5))
    path.move(to: p(7, 4))
    path.addLine(to: p(4.5, 6.5))
    path.addLine(to: p(7, 9))
    return [(path, 1)]
  }

  static let plus = Glyph(viewBox: 16, stroke: 1.3) { k in
    var path = Path()
    path.move(to: CGPoint(x: 8 * k, y: 4.5 * k))
    path.addLine(to: CGPoint(x: 8 * k, y: 11.5 * k))
    path.move(to: CGPoint(x: 4.5 * k, y: 8 * k))
    path.addLine(to: CGPoint(x: 11.5 * k, y: 8 * k))
    return [(path, 1)]
  }

  static let minus = Glyph(viewBox: 16, stroke: 1.3) { k in
    var path = Path()
    path.move(to: CGPoint(x: 4.5 * k, y: 8 * k))
    path.addLine(to: CGPoint(x: 11.5 * k, y: 8 * k))
    return [(path, 1)]
  }

  static let arrowUp = Glyph(viewBox: 16, stroke: 1.5) { k in
    [(verticalArrowPath(k, down: false), 1)]
  }
  static let arrowDown = Glyph(viewBox: 16, stroke: 1.5) { k in
    [(verticalArrowPath(k, down: true), 1)]
  }

  private static func verticalArrowPath(_ k: CGFloat, down: Bool) -> Path {
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: (down ? 16 - y : y) * k) }
    var path = Path()
    path.move(to: p(8, 12.5))
    path.addLine(to: p(8, 3.5))
    path.move(to: p(4.5, 7))
    path.addLine(to: p(8, 3.5))
    path.addLine(to: p(11.5, 7))
    return path
  }

  static let warning = Glyph(viewBox: 16, stroke: 1.5) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    path.move(to: p(8, 2.5))
    path.addLine(to: p(14.2, 13))
    path.addLine(to: p(1.8, 13))
    path.closeSubpath()
    path.move(to: p(8, 6.6))
    path.addLine(to: p(8, 9.6))
    path.move(to: p(8, 11.3))
    path.addLine(to: p(8, 11.5))
    return [(path, 1)]
  }

  static let branch = Glyph(viewBox: 16, stroke: 1.5) { k in
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
    var path = Path()
    for (x, y) in [(3.75, 3.25), (3.75, 12.75), (12.75, 12.75)] as [(CGFloat, CGFloat)] {
      path.addEllipse(
        in: CGRect(x: (x - 1.5) * k, y: (y - 1.5) * k, width: 3 * k, height: 3 * k))
    }
    path.move(to: p(3.75, 4.75))
    path.addLine(to: p(3.75, 11.25))
    path.move(to: p(12.75, 11.25))
    path.addLine(to: p(12.75, 5))
    path.addArc(tangent1End: p(12.75, 3.25), tangent2End: p(11, 3.25), radius: 1.5 * k)
    path.addLine(to: p(8, 3.25))
    path.move(to: p(9.5, 1.5))
    path.addLine(to: p(7.75, 3.25))
    path.addLine(to: p(9.5, 5))
    return [(path, 1)]
  }
}

struct EditorGlyphView: View {
  let glyph: EditorGlyphs.Glyph
  let size: CGFloat
  let color: Color

  var body: some View {
    let k = size / glyph.viewBox
    ZStack {
      ForEach(Array(glyph.parts(k).enumerated()), id: \.offset) { _, part in
        if glyph.fills {
          part.path.fill(color.opacity(part.opacity))
        } else if glyph.rounded {
          part.path.stroke(
            color.opacity(part.opacity),
            style: StrokeStyle(lineWidth: glyph.stroke * k, lineCap: .round, lineJoin: .round))
        } else {
          part.path.stroke(color.opacity(part.opacity), lineWidth: glyph.stroke * k)
        }
      }
    }
    .frame(width: size, height: size)
  }
}

extension EditorGlyphs {
  static func image(_ glyph: Glyph, size: CGFloat, color: NSColor) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
      let k = size / glyph.viewBox
      let resolved = color.usingColorSpace(.sRGB) ?? color
      for part in glyph.parts(k) {
        let path = NSBezierPath(cgPath: part.path.cgPath)
        let ink = resolved.withAlphaComponent(resolved.alphaComponent * part.opacity)
        if glyph.fills {
          ink.setFill()
          path.fill()
        } else {
          ink.setStroke()
          path.lineWidth = glyph.stroke * k
          if glyph.rounded {
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
          }
          path.stroke()
        }
      }
      return true
    }
  }
}
