import AppKit
import OrbeEditorCore
import simd

extension EditingSite {
  var font: NSFont { field?.style.font ?? surface.config.font as NSFont }
  var lineHeight: CGFloat { field?.style.lineHeight ?? surface.config.lineHeight }
  var baseline: CGFloat {
    guard let field else { return surface.config.baseline }
    let font = field.style.font
    return (field.style.lineHeight - (font.ascender - font.descender)) / 2 + font.ascender
  }

  func fieldOrigin(position: SIMD2<Double>? = nil) -> CGPoint? {
    guard let zone, let block = surface.rows.block(ofZone: zone) else { return nil }
    let p = position ?? surface.scrollPosition
    let area = surface.surfaceLayout.text
    return CGPoint(
      x: area.minX + frame.minX - CGFloat(scrollX),
      y: surface.topInset + CGFloat(surface.rows.top(ofBlock: block) - p.y) + frame.minY)
  }

  func hit(_ point: CGPoint, position: SIMD2<Double>? = nil) -> PointerHit? {
    guard let field else { return surface.hit(point, position: position) }
    guard let origin = fieldOrigin(position: position), let env = editingEnvironment() else {
      return nil
    }
    let text = env.text
    let line = Int(((point.y - origin.y) / field.style.lineHeight).rounded(.down))
    let row = min(max(0, line), text.lineCount - 1)
    return PointerHit(
      area: .text, row: row,
      offset: text.lineStart(row)
        + env.geometry.column(atX: point.x - origin.x, row: row, segment: 0).column)
  }

  func character(at point: CGPoint, position: SIMD2<Double>? = nil) -> NSRange? {
    guard let field else { return surface.character(at: point, position: position) }
    guard let origin = fieldOrigin(position: position), let text = currentContent?.text,
      textArea.contains(point)
    else { return nil }
    let row = Int(((point.y - origin.y) / field.style.lineHeight).rounded(.down))
    guard (0..<text.lineCount).contains(row) else { return nil }
    let (source, start) = LineShaper.source(fieldRow: row, in: text)
    let stops = lineStops.stops(LineShaper.display(source), tabWidth: tabWidth)
    let x = point.x - origin.x
    guard x < stops.width, let glyph = stops.glyph(atX: x) else { return nil }
    return text.grapheme(containing: start + ShownMap.identity.column(at: stops.offsets[glyph]))
  }

  var textArea: NSRect {
    let area = surface.surfaceLayout.text
    let top = surface.topInset
    let visible = NSRect(x: area.minX, y: top, width: area.width, height: max(0, area.height - top))
    guard !isBody else { return visible }
    guard let origin = fieldOrigin() else { return .zero }
    let rect = NSRect(
      x: origin.x + CGFloat(scrollX), y: origin.y, width: frame.width, height: frame.height)
    return rect.intersection(visible)
  }

  var visibleRows: ClosedRange<Int> {
    guard isBody else { return 0...max(0, (currentContent?.text.lineCount ?? 1) - 1) }
    let y = surface.scrollPosition.y
    let top = surface.rows.line(atY: y)
    let bottom = surface.rows.line(atY: y + Double(surface.size.height))
    return top...max(top, bottom)
  }

  func segmentRange(_ range: NSRange, row: Int, _ env: EditingEnvironment) -> NSRange {
    let start = env.text.lineStart(row)
    let segment = env.rows.segment(ofColumn: range.location - start, line: row)
    guard let tail = env.rows.columns(ofSegment: segment, line: row).tail else { return range }
    return NSRange(
      location: range.location,
      length: max(0, min(NSMaxRange(range), start + tail) - range.location))
  }

  func textRect(
    _ range: NSRange, row: Int, _ env: EditingEnvironment, marked: MarkedLineGeometry?,
    upstream: Bool = false
  ) -> NSRect {
    let start = env.text.lineStart(row)
    let raised = upstream && range.length == 0
    let segment = env.rows.segment(ofColumn: range.location - start, line: row, upstream: raised)
    let onMarked = marked.flatMap { $0.row == row && $0.segment == segment ? $0 : nil }
    let x0 =
      onMarked?.x(of: range.location)
      ?? env.geometry.place(ofColumn: range.location - start, row: row, upstream: raised).x
    let x1 =
      onMarked?.x(of: NSMaxRange(range))
      ?? env.geometry.place(
        ofColumn: NSMaxRange(range) - start, row: row, upstream: range.length > 0 || upstream
      ).x
    guard isBody else {
      let origin = fieldOrigin() ?? .zero
      return NSRect(
        x: origin.x + x0, y: origin.y + CGFloat(row) * lineHeight, width: x1 - x0,
        height: lineHeight)
    }
    let p = surface.scrollPosition
    let config = surface.config
    return NSRect(
      x: surface.surfaceLayout.column + x0 - CGFloat(p.x),
      y: surface.topInset + CGFloat(surface.rows.y(ofSegment: segment, line: row) - p.y),
      width: x1 - x0, height: config.lineHeight)
  }

  func textRects(
    _ range: NSRange, row: Int, _ env: EditingEnvironment, marked: MarkedLineGeometry?,
    upstream: Bool = false
  ) -> [NSRect] {
    var rects: [NSRect] = []
    var location = range.location
    let end = NSMaxRange(range)
    repeat {
      let piece = segmentRange(
        NSRange(location: location, length: end - location), row: row, env)
      rects.append(textRect(piece, row: row, env, marked: marked, upstream: upstream))
      guard piece.length > 0 else { break }
      location = NSMaxRange(piece)
    } while location < end
    return rects
  }

  var markedLine: MarkedLineGeometry? {
    guard let composition = editor.composition, let env = editingEnvironment() else { return nil }
    return MarkedLineGeometry(
      composition, text: env.text, rows: env.rows, cache: lineStops, tabWidth: tabWidth)
  }

  func markedCharacter(at point: CGPoint) -> Int? {
    guard let marked = markedLine, let text = currentContent?.text,
      let place = row(at: point), place.row == marked.row, place.segment == marked.segment,
      let offset = marked.offset(containingX: lineX(of: point))
    else { return nil }
    return text.grapheme(containing: offset).location
  }

  private func row(at point: CGPoint) -> (row: Int, segment: Int)? {
    guard isBody else {
      guard let origin = fieldOrigin() else { return nil }
      return (Int(((point.y - origin.y) / lineHeight).rounded(.down)), 0)
    }
    let config = surface.config
    guard point.y >= surface.topInset,
      point.x >= surface.surfaceLayout.column,
      case .line(let row, let segment) = surface.rows.item(
        atY: Double(point.y - surface.topInset) + surface.scrollPosition.y)
    else { return nil }
    return (row, segment)
  }

  func lineX(of point: CGPoint) -> CGFloat {
    guard isBody else { return point.x - (fieldOrigin()?.x ?? 0) }
    return point.x - surface.surfaceLayout.column + CGFloat(surface.scrollPosition.x)
  }

  func revealSpan(
    _ range: NSRange?, upstream: Bool = false,
    rows positions: (from: RowPosition, to: RowPosition)?,
    zone inZone: ZoneSpan?
  ) -> Range<Double>? {
    guard let text = currentContent?.text else { return nil }
    if isBody, let inZone {
      let rows = surface.rows
      guard let block = rows.block(ofZone: inZone.zone) else { return nil }
      let unit = Double(surface.config.lineHeight)
      let top = rows.top(ofBlock: block)
      return (top + Double(inZone.top)) / unit..<(top + Double(max(inZone.top, inZone.bottom)))
        / unit
    }
    if isBody, let positions {
      let rows = surface.rows
      let from = rows.unit(of: positions.from, lineCount: text.lineCount)
      return from..<max(from, rows.unit(of: positions.to, lineCount: text.lineCount))
    }
    let primary = editor.state.cursors.primary
    let caret = NSRange(location: primary.position, length: 0)
    let shown = range ?? caret
    let location = min(max(0, shown.location), text.length)
    let end = min(max(location, NSMaxRange(shown)), text.length)
    let lines = text.rows(of: NSRange(location: location, length: end - location))
    let rows = surface.rows
    guard let field else {
      let raised = range == nil ? primary.upstream : upstream && shown.length == 0
      let first = rows.segment(
        ofColumn: location - text.lineStart(lines.lowerBound), line: lines.lowerBound,
        upstream: raised)
      let last = rows.segment(
        ofColumn: end - text.lineStart(lines.upperBound), line: lines.upperBound,
        upstream: raised || end > location)
      return
        (rows.unit(ofLine: lines.lowerBound) + Double(first))..<(rows.unit(
          ofLine: lines.upperBound) + Double(last) + 1)
    }
    guard let zone, let block = rows.block(ofZone: zone) else { return nil }
    let unit = Double(surface.config.lineHeight)
    let top = rows.top(ofBlock: block) + Double(frame.minY)
    let lineHeight = Double(field.style.lineHeight)
    return (top + Double(lines.lowerBound) * lineHeight)
      / unit..<(top + Double(lines.upperBound + 1) * lineHeight) / unit
  }
}
