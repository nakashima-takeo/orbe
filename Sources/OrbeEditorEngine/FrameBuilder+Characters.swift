import OrbeEditorCore

struct InsertedInk {
  let spans: ArraySlice<InsertedCharacters.Span>
  let roles: RoleRuns
  let start: Int

  func pieces(
    of insertion: ShownMap.Insertion
  ) -> [(span: InsertedCharacters.Span, shown: Range<ShownOffset>)] {
    var start = insertion.shown.lowerBound
    let first = spans.partitioningIndex { $0.columns.lowerBound >= insertion.column }
    return spans[first...].prefix { $0.columns.lowerBound == insertion.column }.map { span in
      let shown = start..<start + span.text.count
      start = shown.upperBound
      return (span, shown)
    }
  }
}

struct SegmentCharacters {
  let spans: ArraySlice<SurfaceCharacters.Span>
  let inserted: InsertedInk?
  let range: SegmentRange
  let map: ShownMap

  struct Run {
    var role: SyntaxRole?
    var style: Int?
    var range: Range<ShownOffset>
  }

  func run(at offset: ShownOffset, roles: inout RoleRuns.Cursor, start: Int) -> Run {
    let shown = offset.absolute(from: range.start)
    let target = map.target(at: shown)
    if target.inserted != nil, let run = insertedRun(at: shown) { return run }
    let column = target.column
    let (role, colored) = roles.run(at: start + column)
    let (style, styled) = style(at: column)
    let columns = styled.clamped(to: colored.lowerBound - start..<colored.upperBound - start)
    let same = shown - (column - columns.lowerBound)..<shown + (columns.upperBound - column)
    return Run(
      role: role, style: style,
      range: same.clamped(to: map.text(around: shown)).relative(to: range.start))
  }

  private func insertedRun(at shown: ShownOffset) -> Run? {
    guard let inserted, let insertion = map.insertion(at: shown),
      let piece = inserted.pieces(of: insertion).first(where: { $0.shown.contains(shown) })
    else { return nil }
    let location = inserted.start + piece.span.text.lowerBound
    let own = location + piece.shown.lowerBound.distance(to: shown)
    var roles = inserted.roles.cursor(from: own)
    let (role, colored) = roles.run(at: own)
    let same = shown - (own - colored.lowerBound)..<shown + (colored.upperBound - own)
    return Run(
      role: role, style: piece.span.style,
      range: same.clamped(to: piece.shown).relative(to: range.start))
  }

  func grounds(in window: ClosedRange<ShownOffset>) -> [(style: Int, range: Range<ShownOffset>)] {
    let visible = window.lowerBound..<window.upperBound + 1
    let shown = visible.absolute(from: range.start)
    let last = map.column(at: shown.upperBound - 1)
    var grounds: [(style: Int, range: Range<ShownOffset>)] = []
    for span in spans[first(endingAfter: map.column(at: shown.lowerBound))...] {
      guard span.columns.lowerBound <= last else { break }
      for part in map.shown(ofColumns: span.columns, in: range) where part.overlaps(visible) {
        grounds.append((span.style, part))
      }
    }
    guard let inserted else { return grounds }
    for insertion in map.insertions(in: shown) {
      for piece in inserted.pieces(of: insertion) {
        guard let part = range.part(of: piece.shown), part.overlaps(visible) else { continue }
        grounds.append((piece.span.style, part))
      }
    }
    return grounds
  }

  private func style(at column: Int) -> (style: Int?, columns: Range<Int>) {
    let index = first(endingAfter: column)
    let start = index > spans.startIndex ? spans[index - 1].columns.upperBound : 0
    guard index < spans.endIndex else { return (nil, start..<Int.max) }
    let span = spans[index]
    return span.columns.lowerBound <= column
      ? (span.style, span.columns) : (nil, start..<span.columns.lowerBound)
  }

  private func first(endingAfter column: Int) -> Int {
    spans.partitioningIndex { $0.columns.upperBound > column }
  }
}

extension ArraySlice {
  fileprivate func partitioningIndex(where reaches: (Element) -> Bool) -> Int {
    var (low, high) = (startIndex, endIndex)
    while low < high {
      let middle = (low + high) / 2
      if reaches(self[middle]) { high = middle } else { low = middle + 1 }
    }
    return low
  }
}

extension FrameBuilder {
  func drawCharacterShapes(
    _ characters: SegmentCharacters, _ line: LaidOutLine, rowTop: Double,
    window: ClosedRange<ShownOffset>?, _ c: Context
  ) {
    guard let window, let carets = line.carets else { return }
    let height = c.g.lineHeight.rounded()
    let thickness = max(
      1, (Double(c.config.decorations.strikethroughThickness) * c.g.scale).rounded())
    let strikeTop = (rowTop + (height - thickness) / 2).rounded()
    let (ground, strike) = (rowTop..<(rowTop + height), strikeTop..<(strikeTop + thickness))
    for (style, range) in characters.grounds(in: window) {
      let ink = c.palette.characterStyles[style]
      Self.fill(range, in: (carets, ground), ink.background, to: &characterShapes.under, c)
      if let line = ink.strikethrough {
        Self.fill(range, in: (carets, strike), line, to: &characterShapes.over, c)
      }
    }
  }

  static func fill(
    _ range: Range<ShownOffset>, in area: (carets: CaretMap, y: Range<Double>),
    _ color: FrameColor, to shapes: inout [ShapeInstance], _ c: Context
  ) {
    let g = c.g
    for extent in area.carets.segments(in: range) {
      let left = (c.originX + Double(extent.lowerBound) * g.scale).rounded()
      let right = (c.originX + Double(extent.upperBound) * g.scale).rounded()
      guard right > left else { continue }
      shapes.append(
        ShapeInstance(
          rect: SIMD4(
            Float(left), Float(area.y.lowerBound), Float(right - left),
            Float(area.y.upperBound - area.y.lowerBound)),
          color: color.packed, radius: 0, kind: 0))
    }
  }
}
