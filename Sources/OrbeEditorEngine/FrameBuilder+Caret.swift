import Foundation
import OrbeEditorCore

struct SelectionCursor {
  private let selections: [NSRange]
  private var index: Int

  init(_ selections: [NSRange], from offset: Int) {
    self.selections = selections
    var low = 0
    var high = selections.count
    while low < high {
      let mid = (low + high) / 2
      if NSMaxRange(selections[mid]) <= offset { low = mid + 1 } else { high = mid }
    }
    index = low
  }

  var remaining: Bool { index < selections.count }

  mutating func next(in line: Range<Int>) -> ArraySlice<NSRange> {
    while index < selections.count, NSMaxRange(selections[index]) <= line.lowerBound { index += 1 }
    var end = index
    while end < selections.count,
      selections[end].location < max(line.upperBound, line.lowerBound + 1)
    {
      end += 1
    }
    return selections[index..<end]
  }
}

struct CaretOverlays {
  private let text: TextRope
  private var selections: SelectionCursor
  private let carets: [Int]
  private var caretNext = 0
  private let upstream: [Int]
  private let lastRow: Int
  private let marked: MarkedMaterial?
  private var markedNext = 0
  private let drop: (row: Int, offset: Int)?

  init(_ caret: CaretMaterial, drop: Int?, caretVisible: Bool, text: TextRope, from start: Int) {
    self.text = text
    selections = SelectionCursor(caret.selections, from: start)
    carets = caretVisible && caret.focused ? caret.carets : []
    caretNext = Self.firstIndex(in: carets) { $0 >= start }
    upstream = caret.upstream
    lastRow = text.lineCount - 1
    marked = caret.marked
    if let ranges = marked?.ranges {
      markedNext = Self.firstIndex(in: ranges) { NSMaxRange($0) >= start }
    }
    self.drop = drop.map { (row: text.row(containing: $0), offset: $0) }
  }

  mutating func next(row: Int, line: Range<Int>) -> RowOverlays {
    let selected = selections.remaining ? Array(selections.next(in: line)) : []
    let marked = markedRanges(onRow: row)
    let carets = carets(onRow: row, line: line)
    return RowOverlays(
      content: selected.isEmpty && marked.isEmpty ? nil : text.contentRange(ofRow: row),
      selections: selected,
      carets: carets,
      upstream: upstream.isEmpty
        ? [] : carets.filter { Self.contains(upstream, $0 + line.lowerBound) },
      marked: marked, appearance: self.marked?.appearance ?? MarkedAppearance(),
      drop: drop?.row == row ? drop.map { $0.offset - line.lowerBound } : nil)
  }

  private static func contains(_ items: [Int], _ value: Int) -> Bool {
    let index = firstIndex(in: items) { $0 >= value }
    return index < items.count && items[index] == value
  }

  private static func firstIndex<T>(in items: [T], _ isAfter: (T) -> Bool) -> Int {
    var low = 0
    var high = items.count
    while low < high {
      let mid = (low + high) / 2
      if isAfter(items[mid]) { high = mid } else { low = mid + 1 }
    }
    return low
  }

  private mutating func carets(onRow row: Int, line: Range<Int>) -> [Int] {
    var result: [Int] = []
    while caretNext < carets.count, carets[caretNext] < line.lowerBound { caretNext += 1 }
    while caretNext < carets.count,
      carets[caretNext] < line.upperBound
        || (row == lastRow && carets[caretNext] == line.upperBound)
    {
      result.append(carets[caretNext] - line.lowerBound)
      caretNext += 1
    }
    return result
  }

  private mutating func markedRanges(onRow row: Int) -> [NSRange] {
    guard let ranges = marked?.ranges else { return [] }
    var result: [NSRange] = []
    var index = markedNext
    while index < ranges.count {
      let rows = text.rows(of: ranges[index])
      if rows.upperBound < row {
        index += 1
        markedNext = index
        continue
      }
      if rows.lowerBound > row { break }
      result.append(ranges[index])
      index += 1
    }
    return result
  }
}

struct OverlayPen {
  var originX: Double
  var lineHeight: Double
  var baseline: Double
  var scale: Double
  var cell: Double
  var caretSize: CGSize
  var focused: Bool
  var selection: FrameColor
  var inactiveSelection: FrameColor
  var caret: FrameColor
  var activeClause: FrameColor
  var markedUnderline: FrameColor
  var markedBackground: FrameColor
}

struct OverlayShapes {
  var under: [ShapeInstance] = []
  var over: [ShapeInstance] = []

  mutating func removeAll() {
    under.removeAll(keepingCapacity: true)
    over.removeAll(keepingCapacity: true)
  }
}

extension OverlayShapes {
  mutating func draw(
    _ overlay: SegmentOverlays, _ line: LaidOutLine, rowTop: Double, _ pen: OverlayPen
  ) {
    for selection in overlay.selections { drawSelection(selection, line, rowTop: rowTop, pen) }
    for marked in overlay.marked { drawMarked(marked, line, rowTop: rowTop, pen) }
    for offset in overlay.carets { drawCaret(at: offset, line, rowTop: rowTop, pen) }
    if let offset = overlay.drop { drawDropIndicator(at: offset, line, rowTop: rowTop, pen) }
  }

  mutating func drawSelection(
    _ selection: SegmentOverlays.Selection, _ line: LaidOutLine, rowTop: Double, _ pen: OverlayPen
  ) {
    guard let carets = line.carets else { return }
    var segments = selection.ranges.flatMap(carets.segments)
    if selection.extendsLineEnd {
      segments.append(line.width...(line.width + CGFloat(pen.cell)))
    }
    let bottom = rowTop + pen.lineHeight.rounded()
    let ink = pen.focused ? pen.selection : pen.inactiveSelection
    var painted: ClosedRange<Double>?
    for segment in segments.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      let left = (pen.originX + Double(segment.lowerBound) * pen.scale).rounded()
      let right = (pen.originX + Double(segment.upperBound) * pen.scale).rounded()
      if let last = painted, left <= last.upperBound {
        painted = last.lowerBound...max(last.upperBound, right)
        continue
      }
      if let last = painted { paint(last, rowTop: rowTop, bottom: bottom, ink) }
      painted = left...right
    }
    if let last = painted { paint(last, rowTop: rowTop, bottom: bottom, ink) }
  }

  private mutating func paint(
    _ x: ClosedRange<Double>, rowTop: Double, bottom: Double, _ ink: FrameColor
  ) {
    guard x.upperBound > x.lowerBound else { return }
    under.append(
      ShapeInstance(
        rect: SIMD4(
          Float(x.lowerBound), Float(rowTop), Float(x.upperBound - x.lowerBound),
          Float(bottom - rowTop)),
        color: ink.packed, radius: 0, kind: 0))
  }

  mutating func drawCaret(
    at offset: ShownOffset, _ line: LaidOutLine, rowTop: Double, _ pen: OverlayPen
  ) {
    guard let carets = line.carets else { return }
    let size = pen.caretSize
    let x = (pen.originX + Double(carets.x(at: offset)) * pen.scale).rounded()
    let width = max(1, (Double(size.width) * pen.scale).rounded())
    let height = (Double(size.height) * pen.scale).rounded()
    let top = (rowTop + (pen.lineHeight - height) / 2).rounded()
    over.append(
      ShapeInstance(
        rect: SIMD4(Float(x), Float(top), Float(width), Float(height)),
        color: pen.caret.packed, radius: 0, kind: 0))
  }
}

extension OverlayShapes {
  mutating func drawMarked(
    _ marked: SegmentOverlays.Marked, _ line: LaidOutLine, rowTop: Double, _ pen: OverlayPen
  ) {
    guard let carets = line.carets else { return }
    let scale = pen.scale
    let baseline = rowTop + pen.baseline
    let bottom = rowTop + pen.lineHeight.rounded()
    if marked.filled {
      for (x0, x1) in Self.extents(marked.ranges, carets, pen) {
        under.append(
          ShapeInstance(
            rect: SIMD4(Float(x0), Float(rowTop), Float(x1 - x0), Float(bottom - rowTop)),
            color: pen.markedBackground.packed, radius: 0, kind: 0))
      }
    }
    let thickness = max(1, (1.5 * scale).rounded())
    let inset = scale.rounded()
    let top = (baseline + 1.5 * scale).rounded()
    for (ranges, clause) in marked.clauses {
      let ink =
        clause.underline ?? (clause.active ? pen.activeClause : pen.markedUnderline).packed
      for (x0, x1) in Self.extents(ranges, carets, pen) {
        if let background = clause.background {
          under.append(
            ShapeInstance(
              rect: SIMD4(Float(x0), Float(rowTop), Float(x1 - x0), Float(bottom - rowTop)),
              color: background, radius: 0, kind: 0))
        }
        let left = x0 + inset
        let right = max(left + thickness, x1 - inset)
        over.append(
          ShapeInstance(
            rect: SIMD4(Float(left), Float(top), Float(right - left), Float(thickness)),
            color: ink, radius: Float(thickness / 2), kind: 0))
      }
    }
  }

  private static func extents(
    _ ranges: [Range<ShownOffset>], _ carets: CaretMap, _ pen: OverlayPen
  ) -> [(Double, Double)] {
    ranges.flatMap(carets.segments).map {
      (
        (pen.originX + Double($0.lowerBound) * pen.scale).rounded(),
        (pen.originX + Double($0.upperBound) * pen.scale).rounded()
      )
    }
  }

  mutating func drawDropIndicator(
    at offset: ShownOffset, _ line: LaidOutLine, rowTop: Double, _ pen: OverlayPen
  ) {
    guard let carets = line.carets else { return }
    let dot = max(1, (2 * pen.scale).rounded())
    let x = (pen.originX + Double(carets.x(at: offset)) * pen.scale).rounded() - dot / 2
    var y = rowTop
    while y < rowTop + pen.lineHeight {
      over.append(
        ShapeInstance(
          rect: SIMD4(Float(x), Float(y), Float(dot), Float(min(dot, rowTop + pen.lineHeight - y))),
          color: pen.caret.packed, radius: 0, kind: 0))
      y += dot * 2
    }
  }
}
