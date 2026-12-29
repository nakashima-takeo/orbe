import CoreText
import Foundation
import OrbeEditorCore

protocol LineGeometry {
  func place(ofColumn column: Int, row: Int, upstream: Bool) -> (segment: Int, x: CGFloat)
  func column(atX x: CGFloat, row: Int, segment: Int) -> (column: Int, upstream: Bool)
}

extension LineGeometry {
  func x(ofColumn column: Int, row: Int) -> CGFloat {
    place(ofColumn: column, row: row, upstream: false).x
  }
}

final class LineStopsCache {
  struct Stops {
    let offsets: [ShownOffset]
    let xs: [CGFloat]
    let width: CGFloat
    let carets: CaretMap
    let line: CTLine

    func glyph(atX x: CGFloat) -> Int? {
      var low = 0
      var high = xs.count
      while low < high {
        let mid = (low + high) / 2
        if xs[mid] <= x { low = mid + 1 } else { high = mid }
      }
      return low > 0 ? low - 1 : nil
    }
  }

  private struct Key: Hashable {
    let shown: LineShaper.Displayed
    let tabWidth: CGFloat
  }

  static let capacity = 16
  private var entries: [Key: (stops: Stops, used: UInt64)] = [:]
  private var clock: UInt64 = 0
  private let font: CTFont

  init(font: CTFont) {
    self.font = font
  }

  func stops(_ shown: LineShaper.Displayed, tabWidth: CGFloat) -> Stops {
    clock += 1
    let key = Key(shown: shown, tabWidth: tabWidth)
    if let index = entries.index(forKey: key) {
      entries.values[index].used = clock
      return entries.values[index].stops
    }
    let shaped = LineShaper.shape(shown, font: font, tabWidth: tabWidth)
    let (offsets, xs) = shaped.stops
    let stops = Stops(
      offsets: offsets, xs: xs, width: shaped.width, carets: shaped.carets, line: shaped.line)
    if entries.count >= Self.capacity,
      let oldest = entries.min(by: { $0.value.used < $1.value.used })
    {
      entries.removeValue(forKey: oldest.key)
    }
    entries[key] = (stops, clock)
    return stops
  }
}

struct SegmentStops {
  let range: SegmentRange
  let indent: CGFloat
  let stops: LineStopsCache.Stops
  let lineStart: Int
  let map: ShownMap
  let lineEnd: ShownOffset

  func x(at offset: ShownOffset) -> CGFloat {
    stops.carets.x(at: offset.relative(to: range.start))
  }
}

struct ShapedLineGeometry: LineGeometry {
  let text: TextRope
  let cache: LineStopsCache
  let tabWidth: CGFloat
  let rows: RowLayout

  func stops(_ segment: Int, row: Int) -> SegmentStops {
    let (source, start) = rows.source(row: row, in: text)
    let shown = LineShaper.display(source)
    let wrap = rows.wrap(ofLine: row)
    let segment = min(max(0, segment), (wrap?.segments ?? 1) - 1)
    let range = SegmentRange(segment, of: wrap)
    let stops = cache.stops(
      shown.segment(range.units(in: shown), last: range.end == nil), tabWidth: tabWidth)
    return SegmentStops(
      range: range, indent: segment > 0 ? CGFloat(wrap?.indent ?? 0) : 0, stops: stops,
      lineStart: start, map: source.map, lineEnd: source.end)
  }

  func place(ofColumn column: Int, row: Int, upstream: Bool) -> (segment: Int, x: CGFloat) {
    let segment = rows.segment(ofColumn: column, line: row, upstream: upstream)
    let piece = stops(segment, row: row)
    return (
      segment, piece.indent + piece.x(at: piece.map.shown(ofColumn: column, upstream: upstream))
    )
  }

  func column(atX x: CGFloat, row: Int, segment: Int) -> (column: Int, upstream: Bool) {
    let piece = stops(segment, row: row)
    let (range, map, start) = (piece.range, piece.map, piece.lineStart)
    let end = range.end ?? piece.lineEnd
    let x = x - piece.indent
    let nearer = { (lower: ShownOffset, upper: ShownOffset) in
      abs(x - piece.x(at: lower)) <= abs(piece.x(at: upper) - x) ? lower : upper
    }
    var found = x < 0 ? range.start : end
    if (0...piece.stops.width).contains(x) {
      found = piece.stops.line.offset(nearestX: x).absolute(from: range.start)
      if let inserted = map.insertion(at: found)?.shown, inserted.lowerBound >= range.start,
        inserted.upperBound <= end
      {
        found = nearer(inserted.lowerBound, inserted.upperBound)
      }
    }
    let column = map.column(at: found)
    let cluster = text.grapheme(containing: start + column)
    guard cluster.location < start + column else { return map.caret(at: found, in: range) }
    let left = map.shown(ofColumn: cluster.location - start)
    let right = map.shown(ofColumn: NSMaxRange(cluster) - start, upstream: true)
    if left < range.start || right > end {
      return map.caret(at: left >= range.start ? left : right <= end ? right : found, in: range)
    }
    return map.caret(at: nearer(left, right), in: range)
  }
}

struct MarkedLineGeometry {
  let range: NSRange
  let row: Int
  let segment: Int
  private let anchor: CGFloat
  private let stops: LineStopsCache.Stops

  init?(
    _ composition: Composition, text: TextRope, rows: RowLayout, cache: LineStopsCache,
    tabWidth: CGFloat
  ) {
    let marked = composition.range
    guard marked.location <= composition.changes.edits.first?.range.location ?? marked.location
    else { return nil }
    row = text.row(containing: marked.location)
    let start = text.lineStart(row)
    let column = marked.location - start
    segment = rows.segment(ofColumn: column, line: row)
    let wrap = rows.wrap(ofLine: row)
    var end = min(NSMaxRange(marked), NSMaxRange(text.contentRange(ofRow: row)))
    if let tail = rows.columns(ofSegment: segment, line: row).tail { end = min(end, start + tail) }
    range = NSRange(location: marked.location, length: max(0, end - marked.location))
    let source = rows.source(row: row, in: text).source
    guard !source.map.insertions.contains(where: { $0.column > column && $0.column <= end - start })
    else { return nil }
    let shown = LineShaper.display(source)
    let from = min(source.map.shown(ofColumn: column), shown.end)
    let head = cache.stops(
      shown.segment(SegmentRange(segment, of: wrap).start..<from, last: false), tabWidth: tabWidth)
    anchor = (segment > 0 ? CGFloat(wrap?.indent ?? 0) : 0) + head.width
    let units = text.units(in: range)
    stops = cache.stops(
      LineShaper.display(LineShaper.Source(head: units, length: units.count)), tabWidth: tabWidth)
  }

  func x(of offset: Int) -> CGFloat? {
    guard offset >= range.location, offset <= NSMaxRange(range) else { return nil }
    return anchor
      + stops.carets.x(at: ShownMap.identity.shown(ofColumn: offset - range.location))
  }

  func offset(containingX x: CGFloat) -> Int? {
    guard x >= anchor, x - anchor < stops.width, let glyph = stops.glyph(atX: x - anchor)
    else { return nil }
    return range.location + ShownMap.identity.column(at: stops.offsets[glyph])
  }
}
