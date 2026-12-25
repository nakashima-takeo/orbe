import CoreGraphics
import OrbeEditorCore

extension FrameBuilder {
  func drawNumber(
    _ number: Int, rowTop: Double, inset: CGFloat, font: UInt16, ink: InkColor? = nil, _ c: Context
  ) {
    let g = c.g
    let config = c.config
    let trailing = Double(inset) * g.scale
    let width = Double(config.numberWidth(number).rounded(.up)) * g.scale
    let center = rowTop + g.lineHeight / 2
    let baseline = center + Double(config.gutterAscent - config.gutterDescent) / 2 * g.scale
    var digits: [Int] = []
    var n = number
    repeat {
      digits.append(n % 10)
      n /= 10
    } while n > 0
    var x = g.column - trailing - width
    let color = ink ?? c.palette.gutterText
    for digit in digits.reversed() {
      place(
        Glyph(font: font, glyph: config.digitGlyphs[digit], x: x, baseline: baseline),
        color, .gutter, c)
      x += Double(config.digitAdvances[digit]) * g.scale
    }
  }

  func drawMarks(_ marks: LineMarks, rows: ClosedRange<Int>, lineCount: Int, _ c: Context) {
    let g = c.g
    let config = c.config
    let palette = c.palette
    let x0 = g.column - Double(c.gutter.numbersInset) * g.scale
    let barX = (x0 + Double(config.marks.barInset) * g.scale).rounded()
    let barWidth = (Double(config.marks.barWidth) * g.scale).rounded()
    var index = Self.firstIndex(marks.bars.count) {
      marks.bars[$0].rows.upperBound >= rows.lowerBound
    }
    while index < marks.bars.count, marks.bars[index].rows.lowerBound <= rows.upperBound {
      let kind = marks.bars[index].kind
      var joined = marks.bars[index].rows
      index += 1
      while index < marks.bars.count, marks.bars[index].kind == kind,
        marks.bars[index].rows.lowerBound == joined.upperBound + 1
      {
        joined = joined.lowerBound...marks.bars[index].rows.upperBound
        index += 1
      }
      let ink = kind == .added ? palette.added : palette.modified
      for piece in Self.pieces(joined, g.rows) {
        let top = g.rowTop(piece.lowerBound)
        let bottom = g.rowBottom(piece.upperBound)
        shapes.append(
          ShapeInstance(
            rect: SIMD4(Float(barX), Float(top), Float(barWidth), Float(bottom - top)),
            color: ink.packed, radius: Float(Double(config.marks.barRadius) * g.scale), kind: 0))
      }
    }
    let size = Double(config.marks.triangleSize) * g.scale
    var deletion = Self.firstIndex(marks.deletions.count) {
      marks.deletions[$0] >= rows.lowerBound - 1
    }
    while deletion < marks.deletions.count, marks.deletions[deletion] <= rows.upperBound + 1 {
      let boundary = marks.deletions[deletion]
      deletion += 1
      let y =
        boundary < lineCount
        ? g.rows.y(ofLine: boundary, scale: g.scale)
        : g.rows.y(
          ofSegment: g.rows.segments(ofLine: lineCount - 1), line: lineCount - 1, scale: g.scale)
      let center = g.top + max(y.rounded(), size / 2) - g.scrollY
      shapes.append(
        ShapeInstance(
          rect: SIMD4(Float(barX), Float(center - size / 2), Float(size), Float(size)),
          color: palette.removed.packed, radius: 0, kind: 1))
    }
  }

  private static func pieces(_ rows: ClosedRange<Int>, _ layout: RowLayout) -> [ClosedRange<Int>] {
    var result: [ClosedRange<Int>] = []
    var start = rows.lowerBound
    var index = layout.blocks(above: start)
    while index < layout.count, layout.boundaries[index] <= rows.upperBound {
      let boundary = layout.boundaries[index]
      result.append(start...(boundary - 1))
      start = boundary
      index = layout.blocks(above: boundary)
    }
    result.append(start...rows.upperBound)
    return result
  }

  private static func firstIndex(_ count: Int, _ isAtOrAfter: (Int) -> Bool) -> Int {
    var low = 0
    var high = count
    while low < high {
      let mid = (low + high) / 2
      if isAtOrAfter(mid) { high = mid } else { low = mid + 1 }
    }
    return low
  }
}
