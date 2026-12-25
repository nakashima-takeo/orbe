import AppKit
import OrbeEditorCore

enum PointerArea {
  case numbers, marks, text, overview
}

struct PointerHit {
  var area: PointerArea
  var row: Int
  var offset: Int
  var upstream = false
  var onLine = true
}

extension MetalTextSurface {
  func overviewArea(at point: CGPoint) -> OverviewPointer.Area? {
    guard arrangement.placing.drawsOverview else { return nil }
    let layout = surfaceLayout
    if layout.verticalScrollbar.contains(point) { return .vertical }
    if layout.minimap.contains(point) { return .minimap }
    if layout.horizontalScrollbar.contains(point), scrollState().limits.maximum.x > 0 {
      return .horizontal
    }
    return nil
  }

  func hit(_ point: CGPoint, position: SIMD2<Double>? = nil) -> PointerHit? {
    guard var hit = rawHit(point, position: position) else { return nil }
    guard rows.hasFolds, let text = currentContent?.text, rows.fold(containing: hit.row) != nil
    else { return hit }
    let row = rows.landing(hit.row, toward: 1, lineCount: text.lineCount)
    hit.offset = row > hit.row ? text.lineStart(row) : NSMaxRange(text.contentRange(ofRow: row))
    hit.row = row
    hit.upstream = false
    hit.onLine = false
    return hit
  }

  private func rawHit(_ point: CGPoint, position: SIMD2<Double>?) -> PointerHit? {
    guard let env = bodySite.editingEnvironment() else { return nil }
    let text = env.text
    let p = position ?? scrollPosition
    let gutter = surfaceLayout.gutter
    let column = gutter.width
    let area: PointerArea =
      overviewArea(at: point) != nil
      ? .overview
      : point.x < gutter.action
        ? .marks
        : point.x < column - gutter.numbersInset ? .numbers : point.x < column ? .marks : .text
    let y = Double(point.y - topInset) + p.y
    let item = rows.item(atY: y)
    if let line = rows.line(below: item) {
      guard line < text.lineCount else {
        return PointerHit(area: area, row: text.lineCount - 1, offset: text.length, onLine: false)
      }
      return PointerHit(area: area, row: line, offset: text.lineStart(line), onLine: false)
    }
    guard case .line(let line, let segment) = item, line < text.lineCount else {
      return PointerHit(area: area, row: text.lineCount - 1, offset: text.length)
    }
    let row = max(0, line)
    let x = CGFloat(Double(point.x - column) + p.x)
    let found = env.geometry.column(
      atX: x, row: row, segment: line < 0 ? 0 : rows.clampedTextSegment(segment, line: row))
    return PointerHit(
      area: area, row: row, offset: text.lineStart(row) + found.column, upstream: found.upstream)
  }

  func character(at point: CGPoint, position: SIMD2<Double>? = nil) -> NSRange? {
    guard let text = currentContent?.text,
      let (piece, target) = target(at: point, position: position, in: text), target.inserted == nil
    else { return nil }
    return text.grapheme(containing: piece.lineStart + target.column)
  }

  func isOnInsertedCharacter(_ point: CGPoint) -> Bool {
    guard let text = currentContent?.text else { return false }
    return target(at: point, position: nil, in: text)?.target.inserted != nil
  }

  private func target(
    at point: CGPoint, position: SIMD2<Double>?, in text: TextRope
  ) -> (piece: SegmentStops, target: ShownMap.Target)? {
    let geometry = ShapedLineGeometry(
      text: text, cache: lineStops, tabWidth: bodySite.tabWidth, rows: rows)
    let p = position ?? scrollPosition
    let column = surfaceLayout.column
    let y = Double(point.y - topInset) + p.y
    guard point.x >= column, point.y >= topInset,
      case .line(let row, let offset) = rows.item(atY: y), (0..<text.lineCount).contains(row),
      let segment = RowLayout.textSegment(offset, in: rows.wrap(ofLine: row))
    else { return nil }
    let piece = geometry.stops(segment, row: row)
    let x = CGFloat(Double(point.x - column) + p.x) - piece.indent
    guard x >= 0, x < piece.stops.width, let glyph = piece.stops.glyph(atX: x) else {
      return nil
    }
    let shown = piece.stops.offsets[glyph].absolute(from: piece.range.start)
    return (piece, piece.map.target(at: shown))
  }

  struct LinkHit: Equatable {
    let row: Int
    let range: NSRange
    let raw: String
  }

  func link(at point: CGPoint) -> LinkHit? {
    guard let text = currentContent?.text, let character = character(at: point) else { return nil }
    let row = text.row(containing: character.location)
    let start = text.lineStart(row)
    let length = min(NSMaxRange(text.contentRange(ofRow: row)) - start, LineShaper.limit)
    let line = text.substring(NSRange(location: start, length: length))
    guard
      let match = LinkDetector.links(in: line, schemes: presentation.linkSchemes).first(where: {
        NSLocationInRange(character.location - start, $0.range)
      })
    else { return nil }
    return LinkHit(row: row, range: match.range, raw: match.raw)
  }
}
