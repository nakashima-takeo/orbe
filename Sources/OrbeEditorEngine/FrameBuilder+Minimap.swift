import Foundation
import OrbeEditorCore

struct MinimapFrame {
  var rect = SIMD4<Float>(0, 0, 0, 0)
  var chunks: [MinimapChunk] = []
  var uniforms = MinimapUniforms()
  var scale = 2
  var decorations: [ShapeInstance] = []
  var placement: MinimapLayout?

  mutating func reset() {
    rect = SIMD4(0, 0, 0, 0)
    chunks.removeAll(keepingCapacity: true)
    decorations.removeAll(keepingCapacity: true)
    placement = nil
  }
}

struct MinimapChunk {
  let cells: [MinimapCellInstance]
  let top: Float
}

struct MinimapUniforms {
  var origin = SIMD2<Float>(0, 0)
  var cell = SIMD2<Float>(0, 0)
  var glyph = SIMD2<Float>(0, 0)
  var ratio: Float = 1
  var opacity: Float = 1
}

extension FrameBuilder {
  func buildMinimap(
    _ layout: SurfaceLayout, lines: (first: CGFloat, visible: CGFloat), _ source: Source,
    _ content: SurfaceContent, _ c: Context
  ) {
    let material = source.material
    let cells = source.minimapCells
    let g = c.g
    let area = layout.minimap
    let s = g.scale
    let width = (Double(area.width) * s).rounded()
    guard width > 0, area.height > 0 else { return }
    let text = content.text
    let rows = material.rows
    let placement = MinimapLayout(
      lineCount: MinimapCells.count(text: text, rows: rows), firstLine: lines.first,
      visibleLines: lines.visible, height: area.height, previous: source.previousPlacement)
    minimap.placement = placement
    let scale = s >= 2 ? 2 : 1
    let factor = Float(s) / Float(scale)
    minimap.scale = scale
    let x = (Double(area.minX) * s).rounded()
    minimap.rect = SIMD4(Float(x), 0, Float(width), Float(g.height))
    let canvas = Int(area.width * CGFloat(scale))
    let columns = MinimapLine.columns(canvasWidth: canvas, scale: scale)
    let gutter = CGFloat(MinimapLine.gutter) / CGFloat(scale)
    let limit = max(0, Int(area.width - gutter))
    cells.beginFrame(
      MinimapCells.Key(
        columns: columns, heads: max(columns, limit) + 2, tabSize: c.tabColumns,
        wrapWidth: rows.wrapping?.width, cell: Double(c.config.cell)))
    minimap.uniforms = MinimapUniforms(
      origin: SIMD2(Float(x) + Float(MinimapLine.gutter) * factor, 0),
      cell: SIMD2(Float(scale) * factor, Float(2 * scale) * factor),
      glyph: SIMD2(Float(scale), Float(2 * scale)),
      ratio: Float(MinimapCharSheet.glyphRatio(dark: c.palette.overview.dark)),
      opacity: Float(MinimapCharSheet.opacity))
    guard !placement.lines.isEmpty else { return }
    let firstChunk = placement.lines.lowerBound / MinimapCells.lines
    let lastChunk = (placement.lines.upperBound - 1) / MinimapCells.lines
    let chunks = (firstChunk...lastChunk).map { index in
      let chunk = cells.chunk(index, text: text, roles: content.roles, rows: rows)
      if !chunk.cells.isEmpty {
        let top = Double(placement.y(ofLine: index * MinimapCells.lines)) * s
        minimap.chunks.append(MinimapChunk(cells: chunk.cells, top: Float(top)))
      }
      return MinimapRows.Piece(
        heads: chunk.heads,
        shift: MinimapRows.start(ofRow: index * MinimapCells.lines, text: text, layout: rows)
          - chunk.heads.starts[0])
    }
    var decorations = MinimapDecorations(
      placement: placement, material: material, palette: c.palette.overview,
      rows: MinimapRows(
        text: text, layout: rows, chunks: chunks, first: firstChunk * MinimapCells.lines,
        tabSize: c.tabColumns, gutter: gutter, limit: limit),
      width: area.width, scale: CGFloat(scale), pixel: s)
    decorations.draw()
    minimap.decorations = decorations.shapes
  }
}

private struct MinimapDecorations {
  let placement: MinimapLayout
  let material: FrameMaterial
  let palette: OverviewPalette
  let rows: MinimapRows
  let width: CGFloat
  let scale: CGFloat
  let pixel: Double
  private(set) var shapes: [ShapeInstance] = []

  private struct Inline {
    let ranges: [NSRange]
    let color: FrameColor
    let row: FrameColor
  }

  mutating func draw() {
    let gutter = rows.gutter
    let selections = rows.visible(Self.cursorRanges(material.caret), lines: placement.lines)
    var highlighted = [Bool](repeating: false, count: placement.lines.count)
    let first = placement.lines.lowerBound
    for selection in selections {
      let span = rows.rows(of: selection)
      for row in Range(span).clamped(to: placement.lines) { highlighted[row - first] = true }
      guard span.count > 1 else { continue }
      let top = placement.y(ofLine: span.lowerBound)
      let bottom = placement.y(ofLine: span.upperBound)
      fill(
        x: gutter, y: top, width: width - gutter, height: bottom - top, palette.minimapSelectionRow)
    }
    let highlights = material.highlights
    let crowded = highlights.crowded
    let inline = [
      Inline(
        ranges: crowded ? Array(highlights.current.prefix(1)) : [], color: palette.minimapFind,
        row: palette.minimapFindRow),
      Inline(
        ranges: crowded ? [] : highlights.find, color: palette.minimapFind,
        row: palette.minimapFindRow),
      Inline(ranges: highlights.word, color: palette.minimapWord, row: palette.minimapWordRow),
    ]
    for item in inline {
      for range in rows.visible(item.ranges, lines: placement.lines) {
        for row in Range(rows.rows(of: range)).clamped(to: placement.lines)
        where !highlighted[row - first] {
          highlighted[row - first] = true
          fill(
            x: gutter, y: placement.y(ofLine: row), width: width - gutter,
            height: MinimapLayout.lineHeight, item.row)
        }
      }
    }
    for selection in selections { fillRanges([selection], palette.minimapSelection) }
    for item in inline.reversed() {
      fillRanges(rows.visible(item.ranges, lines: placement.lines), item.color)
    }
    drawGitMarks()
  }

  private static func cursorRanges(_ caret: CaretMaterial) -> [NSRange] {
    var ranges: [NSRange] = []
    ranges.reserveCapacity(caret.selections.count + caret.collapsed.count)
    var i = 0
    for offset in caret.collapsed {
      while i < caret.selections.count, caret.selections[i].location < offset {
        ranges.append(caret.selections[i])
        i += 1
      }
      ranges.append(NSRange(location: offset, length: 0))
    }
    ranges += caret.selections[i...]
    return ranges
  }

  private mutating func fillRanges(_ ranges: some Collection<NSRange>, _ color: FrameColor) {
    for range in ranges where range.length > 0 {
      let span = rows.rows(of: range)
      for row in Range(span).clamped(to: placement.lines) {
        let start = rows.lineStart(row)
        let end = row == span.upperBound ? NSMaxRange(range) - start : rows.length(row: row)
        let x1 = rows.x(row: row, at: max(range.location, start) - start, width: width)
        let x2 = rows.x(row: row, at: end, width: width)
        fill(
          x: x1, y: placement.y(ofLine: row), width: max(0, x2 - x1),
          height: MinimapLayout.lineHeight, color)
      }
    }
  }

  private mutating func drawGitMarks() {
    let x = 2 / scale
    let width = 2 / scale
    let marks = material.marks
    let layout = rows.layout
    for bar in marks.bars {
      let color = bar.kind == .added ? palette.minimapAdded : palette.minimapModified
      let span =
        layout.height(
          before: bar.rows.lowerBound)..<layout.height(
          before: bar.rows.upperBound + 1)
      for row in span.clamped(to: placement.lines) {
        fill(
          x: x, y: placement.y(ofLine: row), width: width, height: MinimapLayout.lineHeight, color)
      }
    }
    for boundary in marks.deletions {
      let row = max(0, layout.height(before: boundary) - 1)
      guard placement.lines.contains(row) else { continue }
      fill(
        x: x, y: placement.y(ofLine: row), width: width, height: MinimapLayout.lineHeight,
        palette.minimapRemoved)
    }
  }

  private mutating func fill(
    x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, _ color: FrameColor
  ) {
    guard width > 0, height > 0 else { return }
    let left = (Double(x) * pixel).rounded()
    let top = (Double(y) * pixel).rounded()
    let right = (Double(x + width) * pixel).rounded()
    let bottom = (Double(y + height) * pixel).rounded()
    guard right > left, bottom > top else { return }
    shapes.append(
      ShapeInstance(
        rect: SIMD4(Float(left), Float(top), Float(right - left), Float(bottom - top)),
        color: color.packed, radius: 0, kind: 0))
  }
}

private struct MinimapRows {
  struct Piece {
    let heads: MinimapHeads
    let shift: Int

    func start(_ index: Int) -> Int { heads.starts[index] + shift }
  }

  let text: TextRope
  let layout: RowLayout
  let chunks: [Piece]
  let first: Int
  let tabSize: Int
  let gutter: CGFloat
  let limit: Int

  private func locate(_ row: Int) -> (piece: Piece, index: Int) {
    let local = row - first
    return (chunks[local / MinimapCells.lines], local % MinimapCells.lines)
  }

  static func start(ofRow row: Int, text: TextRope, layout: RowLayout) -> Int {
    guard let wraps = layout.wrapping?.lines else { return text.lineStart(row) }
    let found = wraps.line(atHeight: row)
    let wrap = layout.wrap(ofLine: found.line)
    guard let segment = RowLayout.textSegment(found.offset, in: wrap) else {
      return found.line + 1 < text.lineCount ? text.lineStart(found.line + 1) : text.length
    }
    return text.lineStart(found.line) + layout.columns(ofSegment: segment, line: found.line).head
  }

  func row(containing offset: Int) -> Int {
    guard let head = chunks.first, let tail = chunks.last, offset >= head.start(0),
      offset < tail.start(tail.heads.starts.count - 1)
    else {
      let line = text.row(containing: offset)
      return layout.height(before: line)
        + layout.segment(ofColumn: offset - text.lineStart(line), line: line)
    }
    var chunk = 0
    var high = chunks.count - 1
    while chunk < high {
      let mid = (chunk + high + 1) / 2
      if chunks[mid].start(0) <= offset { chunk = mid } else { high = mid - 1 }
    }
    let piece = chunks[chunk]
    var low = 0
    high = piece.heads.starts.count - 2
    while low < high {
      let mid = (low + high + 1) / 2
      if piece.start(mid) <= offset { low = mid } else { high = mid - 1 }
    }
    return first + chunk * MinimapCells.lines + low
  }

  func rows(of range: NSRange) -> ClosedRange<Int> {
    let first = row(containing: range.location)
    return first...max(first, row(containing: NSMaxRange(range)))
  }

  func lineStart(_ row: Int) -> Int {
    let (piece, index) = locate(row)
    return piece.start(index)
  }

  func length(row: Int) -> Int {
    let (piece, index) = locate(row)
    var head = piece.heads.head(index)
    guard piece.heads.isComplete(index) else { return head.count }
    if head.last == 0x0A { head = head.dropLast() }
    if head.last == 0x0D { head = head.dropLast() }
    return head.count
  }

  func visible(_ ranges: [NSRange], lines: Range<Int>) -> ArraySlice<NSRange> {
    guard !ranges.isEmpty else { return [] }
    let start = lineStart(lines.lowerBound)
    let (piece, index) = locate(lines.upperBound - 1)
    let end = piece.start(index + 1)
    var low = 0
    var high = ranges.count
    while low < high {
      let mid = (low + high) / 2
      if NSMaxRange(ranges[mid]) > start
        || (ranges[mid].length == 0 && ranges[mid].location >= start)
      {
        high = mid
      } else {
        low = mid + 1
      }
    }
    var upper = low
    while upper < ranges.count, ranges[upper].location <= end { upper += 1 }
    return ranges[low..<upper]
  }

  func x(row: Int, at index: Int, width: CGFloat) -> CGFloat {
    let (piece, line) = locate(row)
    let indent = piece.heads.indents[line]
    guard index > 0 else { return gutter + CGFloat(indent) }
    guard gutter + CGFloat(indent + index) < width else { return width }
    var column = indent
    for unit in piece.heads.head(line).prefix(min(index, length(row: row))) {
      column += MinimapLine.decorationWidth(of: unit, tabSize: tabSize)
      if column >= limit { return gutter + CGFloat(limit) }
    }
    return gutter + CGFloat(column)
  }
}
