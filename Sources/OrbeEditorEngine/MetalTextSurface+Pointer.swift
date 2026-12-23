import AppKit
import OrbeEditorCore

/// 面の上の場所——行番号の数字の列・git の印の列と記号の列・本文（最終行より下の空き地を含む）・俯瞰（ミニマップと縦横の
/// スクロールバー）。
enum PointerArea {
  case numbers, marks, text, overview
}

/// 面の座標の点を本文の言葉にしたもの。
struct PointerHit {
  var area: PointerArea
  var row: Int
  /// いちばん近い書記素の境（最終行より下なら本文の終わり）と、その付き（→ `Cursor.upstream`）。
  var offset: Int
  var upstream = false
  /// 文書の行の上か（差し込みの上は、次の文書の行に当たるが文書の行の上ではない）。
  var onLine = true
}

extension MetalTextSurface {
  /// 点（flipped、pt）の上の俯瞰の区画（置き場が俯瞰を描かせていなければ nil）。横スクロールバーは横に続く本文がある
  /// ときだけ。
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

  /// 面の座標の点（flipped、pt）の場所。行は縦の並び（`RowLayout`）で引き、推定が無い——遠くへ飛んだ直後でも、ポインタの
  /// 下の行・字に当たる。差し込みと帯の上は、その下の文書の行の行頭（最終行の後の塊の上なら本文の終わり）に当たる。
  /// 当たる所はいつも見えている行——その行か本文の終わりが畳まれていれば、その先の最初の見えている行の行頭（先に無ければ、
  /// 手前の最後の見えている行の行末）に当たる。`position` はスクロールの位置（省けば今の位置）。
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

  /// 畳みを数えない、面の座標の点の場所（→ `hit`）。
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

  /// 点を含む書記素。点が文書の行の字の上でなければ（行番号の列・行末より右・字の無い行・差し込み・差し込んだ字・最終行より
  /// 下の空き地）nil。`position` はスクロールの位置（省けば今の位置）。
  func character(at point: CGPoint, position: SIMD2<Double>? = nil) -> NSRange? {
    guard let text = currentContent?.text,
      let (piece, target) = target(at: point, position: position, in: text), target.inserted == nil
    else { return nil }
    return text.grapheme(containing: piece.lineStart + target.column)
  }

  /// 点が、文書の行の中へ差し込んだ字の上か。
  func isOnInsertedCharacter(_ point: CGPoint) -> Bool {
    guard let text = currentContent?.text else { return false }
    return target(at: point, position: nil, in: text)?.target.inserted != nil
  }

  /// 点の下の、文書の行に描いた字（差し込んだ字を含む）と、その段。当たりと同じ組版の行から引くので、右から左の字の並びでも
  /// 見た目の字に当たる。字の上でなければ nil。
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

  /// 点の下の字が URL の中なら、その行・行内区間・元記述文字列（パーセント符号化前）。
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
