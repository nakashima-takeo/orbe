import CoreText
import Foundation
import OrbeEditorCore

/// 行の横位置の問い合わせ（↑↓の覚えた位置・クリック・ドラッグ）。位置は行頭からの UTF-16 の距離、x は行の左端（本文の
/// 区画の行頭。続きの段の字下げを含む）からの pt。折り返した行は段ごとに問う——折り返さない行は 1 段。
protocol LineGeometry {
  /// 行 `row` の位置 `column` の段と x。描く所が 2 つある位置は、付き（→ `Cursor.upstream`）なら前、そうでなければ後ろ。
  func place(ofColumn column: Int, row: Int, upstream: Bool) -> (segment: Int, x: CGFloat)
  /// 行 `row` の段 `segment` の中で x にいちばん近い書記素の境と、その付き（→ `Cursor.upstream`）。段の左より左は段の頭、
  /// 右より右は段の終わり（最後の段なら、描かない部分を含めた行の終わり）。
  func column(atX x: CGFloat, row: Int, segment: Int) -> (column: Int, upstream: Bool)
}

extension LineGeometry {
  /// 行 `row` の位置 `column` の x（付きなし）。
  func x(ofColumn column: Int, row: Int) -> CGFloat {
    place(ofColumn: column, row: row, upstream: false).x
  }
}

/// 組んだ行（段）の字の位置を覚える入れ物（main。面ごと）。鍵は描く単位の列とタブの刻みで、本文の版に依らない——打鍵の
/// 前後で変わらない行と段は組み直さない。main が問う行は少ない（キャレットの行・↑↓の先・ポインタの下）ので、少しだけ覚え、溢れたら最も
/// 古く使われた 1 つを捨てる（打鍵のたびに変わる長い行の古い結果を、1 つずつ手放す）。
final class LineStopsCache {
  struct Stops {
    /// 組んだ列の中の字の位置と x（左から右へ増えていく）。
    let offsets: [ShownOffset]
    let xs: [CGFloat]
    let width: CGFloat
    let carets: CaretMap
    let line: CTLine

    /// x 以下にある最後の字の番号（どの字より左なら nil）。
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

  /// 描く単位の列 `shown`（行か段の中身）を組んだ字の位置。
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

/// 行の段 1 つを組んだ字の位置（main）——段の区間・字下げ（pt）と、段を組んだ字の位置（位置は段の頭から）と、行頭の
/// オフセット・行の対応・行の中身の終わり。
struct SegmentStops {
  let range: SegmentRange
  let indent: CGFloat
  let stops: LineStopsCache.Stops
  let lineStart: Int
  let map: ShownMap
  let lineEnd: ShownOffset

  /// 位置 `offset`（行の頭から）の x（段の左端から）。
  func x(at offset: ShownOffset) -> CGFloat {
    stops.carets.x(at: offset.relative(to: range.start))
  }
}

/// 描画と同じ組版の規則（`LineShaper` と `CaretMap`）と、縦の並びの行ごとの折り返しで答える、本文の写しの行の横位置。
/// 折り返した行は、描画と同じく段ごとに独立した行として組む。
struct ShapedLineGeometry: LineGeometry {
  let text: TextRope
  let cache: LineStopsCache
  let tabWidth: CGFloat
  /// 本文の写しと同じ時点の縦の並び（行ごとの折り返し）。
  let rows: RowLayout

  /// 行 `row` の段 `segment` を組んだ字の位置。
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

  /// x にいちばん近い描く位置を、キャレットの立てる所へ寄せる。差し込みの上なら、キャレットが段の中に描かれる端へ（両方描かれる
  /// か、どちらも描かれなければ、近い方へ）、本文の字の途中なら書記素の境へ（組版の字の単位と OS の書記素が違えば、段の中に
  /// 見えている端のうち x の近い方へ）。答えの位置は、本文の字のある段なら、必ずその段に描く。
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

/// 変換中の未確定の文字の横位置（IME が問う文字の矩形と点の下の字）。未確定の先頭の x は、今の折り返しで未確定の先頭を含む段の
/// 頭から未確定の先頭までを、今の本文から組んで出す（段の頭と同じ本文の描く単位で切る）——変換中は未確定より前の中身が変わら
/// ないので、中身を鍵に覚えた組版に当たり、組むのは段の頭が動いたときだけ。未確定の中は、その x に未確定の文字列だけを組んだ x を足す（打鍵ごとに組む
/// のは未確定の長さだけ）。境目の字詰め・合字・右から左の字・タブの位置・段の終わりで描画とわずかにずれうるが、候補窓の
/// 位置には効かない。
struct MarkedLineGeometry {
  /// 未確定のうち、先頭の行の、先頭の段にある部分（文書の座標）。
  let range: NSRange
  let row: Int
  /// 未確定の先頭を含む段。
  let segment: Int
  private let anchor: CGFloat
  private let stops: LineStopsCache.Stops

  /// 未確定の先頭より前の中身が変換の前のままでないとき（IME が未確定の内側を指して先頭が後ろへずれた）か、`range` の
  /// 途中か終わりに字を差し込んでいるときは nil。`rows` は今の本文の縦の並び。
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

  /// 未確定の中（両端を含む）の位置の x（行の左端から）。外なら nil。
  func x(of offset: Int) -> CGFloat? {
    guard offset >= range.location, offset <= NSMaxRange(range) else { return nil }
    return anchor
      + stops.carets.x(at: ShownMap.identity.shown(ofColumn: offset - range.location))
  }

  /// x（行の左端から）を含む未確定の字の位置。未確定の字の上でなければ nil。
  func offset(containingX x: CGFloat) -> Int? {
    guard x >= anchor, x - anchor < stops.width, let glyph = stops.glyph(atX: x - anchor)
    else { return nil }
    return range.location + ShownMap.identity.column(at: stops.offsets[glyph])
  }
}
