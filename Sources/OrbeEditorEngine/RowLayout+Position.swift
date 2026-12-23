import Foundation
import OrbeEditorCore

/// 縦の並びの中の位置・見えている範囲（→ `RowLayout`）。
extension RowLayout {
  /// 縦の位置にあるもの——文書の行（と、その行の上端から何段下か。行の高さより小さく、段の数以上になりうる——字を引く
  /// ときは `clampedTextSegment` で止める）か、塊か、畳みの帯（畳みの添字）。
  enum Item: Equatable {
    case line(Int, segment: Int)
    case block(Int)
    case band(Int)
  }

  /// 文書の行 `line` の列 `column` を描く段（→ `WrappedLine.segment`）。
  func segment(ofColumn column: Int, line: Int, upstream: Bool = false) -> Int {
    wrap(ofLine: line)?.segment(
      at: map(ofLine: line).shown(ofColumn: column, upstream: upstream), upstream: upstream) ?? 0
  }

  /// 文書の行 `line` の段 `segment` に描く本文の字の、列の範囲——最初の字の列と、最後の字の次の列（最後の段なら nil）。
  func columns(ofSegment segment: Int, line: Int) -> (head: Int, tail: Int?) {
    let range = SegmentRange(segment, of: wrap(ofLine: line))
    let map = map(ofLine: line)
    return (map.column(at: range.start), range.end.map(map.column))
  }

  /// 段 `from` から進む向き `step`（正なら下、負なら上）に、上下の移動が止まる最初の段——差し込んだ字だけの段を飛ばす。
  /// `skipsFolds` なら畳んだ行も飛ばし、進む先に見えている行が無ければ、反対の向きの最初の段（→ `landing`）。文書の外の行
  /// なら、そのまま。
  func stop(
    from place: (row: Int, segment: Int), toward step: Int, skipsFolds: Bool, in text: TextRope
  ) -> (row: Int, segment: Int) {
    var ((row, segment), step) = (place, step)
    while (0..<text.lineCount).contains(row) {
      let line = skipsFolds ? landing(row, toward: step, lineCount: text.lineCount) : row
      if line != row {
        step = line - row
        (row, segment) = (line, step > 0 ? 0 : segments(ofLine: line) - 1)
      }
      if let found = stop(inLine: row, from: segment, toward: step, in: text) {
        return (row, found)
      }
      row += step.signum()
      segment = step > 0 || row < 0 ? 0 : segments(ofLine: row) - 1
    }
    return (row, segment)
  }

  /// 文書の行 `line` の段 `segment` から進む向き `step` に、上下の移動が止まる最初の段（行の中に無ければ nil）。本文の字の無い行に
  /// 字を差し込んだなら、キャレットを描く最後の段。
  private func stop(
    inLine line: Int, from segment: Int, toward step: Int, in text: TextRope
  ) -> Int? {
    guard let wrap = wrap(ofLine: line), !map(ofLine: line).insertions.isEmpty else {
      return segment
    }
    let length = text.contentRange(ofRow: line).length
    guard length > 0 else {
      return step > 0 || segment == wrap.segments - 1 ? wrap.segments - 1 : nil
    }
    let (head, tail) = columns(ofSegment: segment, line: line)
    guard head == tail ?? length else { return segment }
    let column = step > 0 ? head : head - 1
    return (0..<length).contains(column) ? self.segment(ofColumn: column, line: line) : nil
  }

  /// 文書の行 `line` の段の下端（表示の単位。行の下の差し込みは含めない）。
  func unit(endOfLine line: Int) -> Double { unit(ofLine: line) + Double(segments(ofLine: line)) }

  /// y にある項目。塊・帯・文書の行の順に当てる。文書の行は範囲に収めない——先頭より上は負の行、最後の項目より下は行数
  /// 以上の行（どちらも段 0）。項目と段の上端のわずかに上は、その項目・段とみなす——上端に置いた y が、行と y の間の丸め
  /// （表示の単位との行き来・端数の高さの累積）で上の項目に化けない。y から項目・行・位置を引く道はどれもここを通る。
  func item(atY y: Double, scale: Double = 1) -> Item {
    let y = y + lineHeight * scale * Self.slack
    var low = 0
    var high = boundaries.count
    while low < high {
      let mid = (low + high) / 2
      if top(ofBlock: mid, scale: scale) <= y { low = mid + 1 } else { high = mid }
    }
    if low > 0, y < top(ofBlock: low - 1, scale: scale) + heights[low - 1] * scale {
      return .block(low - 1)
    }
    let band = self.band(atY: y, scale: scale)
    if let index = band.band { return .band(index) }
    let unit = Int(
      ((y - (prefix[low] + band.above) * scale) / (lineHeight * scale)).rounded(.down))
    let found = line(atHeight: unit)
    return .line(found.line, segment: found.offset)
  }

  /// y にある文書の行。塊か帯の上なら次の文書の行（→ `line(below:)`）。範囲に収めない。
  func line(atY y: Double, scale: Double = 1) -> Int { line(at: item(atY: y, scale: scale)) }

  /// 項目 `item` の文書の行。塊か帯なら次の文書の行（→ `line(below:)`）。範囲に収めない。
  func line(at item: Item) -> Int {
    if case .line(let line, _) = item { return line }
    return line(below: item) ?? 0
  }

  /// 塊か帯 `item` の下の文書の行——塊は境の行（最終行の後の塊なら行数）、帯は畳みの最初の行。文書の行なら nil。
  func line(below item: Item) -> Int? {
    switch item {
    case .line: nil
    case .block(let index): boundaries[index]
    case .band(let index): folds.starts[index]
    }
  }

  /// y の範囲 `from...to` に掛かる文書の行（行数 `lineCount` の文書。無ければ nil）。
  func lines(from: Double, to: Double, lineCount: Int, scale: Double = 1) -> ClosedRange<Int>? {
    lines(from: item(atY: from, scale: scale), to: to, lineCount: lineCount, scale: scale)
  }

  /// y の範囲の始まりにある項目 `first`（→ `item(atY:)`）から y `to` までに掛かる文書の行（行数 `lineCount` の文書。無ければ
  /// nil）。
  func lines(from first: Item, to: Double, lineCount: Int, scale: Double = 1) -> ClosedRange<Int>? {
    let first = max(0, line(at: first))
    let last: Int
    switch item(atY: to, scale: scale) {
    case .line(let line, _): last = min(lineCount - 1, line)
    case .block(let index): last = min(lineCount - 1, boundaries[index] - 1)
    case .band(let index): last = min(lineCount - 1, folds.starts[index] - 1)
    }
    return first <= last ? first...last : nil
  }

  /// y の範囲 `from..<to` に掛かる塊の番号。
  func blocks(from: Double, to: Double, scale: Double = 1) -> Range<Int> {
    var low = 0
    var high = boundaries.count
    while low < high {
      let mid = (low + high) / 2
      if top(ofBlock: mid, scale: scale) + heights[mid] * scale <= from {
        low = mid + 1
      } else {
        high = mid
      }
    }
    var end = low
    while end < boundaries.count, top(ofBlock: end, scale: scale) < to { end += 1 }
    return low..<end
  }

  // MARK: - 縦の並びの中の位置

  /// 縦の位置 `y` にある所を、縦の並びの中の位置で（段の粒度。`lineCount` 行の文書）。文書の行の中ならその行と、行の上端
  /// から何段下か（範囲に収める——先頭より上は先頭の行の段 0、最後の行より下は最後の行の高さの最後の段）、塊の中なら塊の
  /// 下の文書の行（最終行の後の塊なら行数）と、その上端からの負の段、帯の上なら畳みの最初の行の段 0（その行の上端は
  /// 帯の上端）。段の境のわずかに上は境の段とみなす（`item(atY:)` と同じ許容）。
  func position(atY y: Double, lineCount: Int) -> RowPosition {
    position(of: item(atY: y), atY: y, lineCount: lineCount)
  }

  /// y にある項目 `item`（→ `item(atY:)`）の、縦の並びの中の位置（→ `position(atY:lineCount:)`）。
  func position(of item: Item, atY y: Double, lineCount: Int) -> RowPosition {
    switch item {
    case .line(let line, let segment):
      guard line >= 0 else { return RowPosition(line: 0) }
      let last = max(0, lineCount - 1)
      guard line <= last else {
        return RowPosition(line: last, offset: max(0, height(ofLine: last) - 1))
      }
      return RowPosition(line: line, offset: segment)
    case .block(let index):
      let line = boundaries[index]
      let offset = (y / lineHeight + Self.slack - unit(ofLine: line)).rounded(.down)
      return RowPosition(line: line, offset: Int(offset))
    case .band(let index):
      return RowPosition(line: folds.starts[index])
    }
  }

  /// 位置の上端（表示の単位。`lineCount` 行の文書）。行は `0...lineCount` に収め、行の中の段は行の高さで、差し込みの中を
  /// 指す負の段は、その差し込みの頭で止める。
  func unit(of position: RowPosition, lineCount: Int) -> Double {
    let line = min(max(0, position.line), lineCount)
    let top = unit(ofLine: line)
    guard position.offset < 0 else {
      let height = line < lineCount ? height(ofLine: line) : 1
      return top + Double(min(position.offset, max(0, height - 1)))
    }
    let inserted = (prefix[blocks(above: line)] - prefix[blocks(above: line - 1)]) / lineHeight
    return top + max(Double(position.offset), -inserted)
  }

  /// 位置 `position` の読んでいた所（本文 `text` の上）。段は、その段の頭の字の位置に直す。
  func reading(of position: RowPosition, in text: TextRope) -> ReadingPosition {
    guard position.line < text.lineCount else {
      return ReadingPosition(offset: text.length + 1, rows: min(0, position.offset))
    }
    let head = text.lineStart(position.line)
    guard position.offset >= 0 else {
      return ReadingPosition(offset: head, rows: position.offset)
    }
    let offset = min(position.offset, max(0, height(ofLine: position.line) - 1))
    let segment = clampedTextSegment(offset, line: position.line)
    return ReadingPosition(
      offset: head + columns(ofSegment: segment, line: position.line).head, rows: offset - segment)
  }

  /// 読んでいた所 `reading` の位置（`reading(of:in:)` の逆）——字を含む段から数える。
  func position(ofReading reading: ReadingPosition, in text: TextRope) -> RowPosition {
    guard reading.offset <= text.length else {
      return RowPosition(line: text.lineCount, offset: min(0, reading.rows))
    }
    let point = text.point(at: reading.offset)
    guard reading.rows >= 0 else { return RowPosition(line: point.row, offset: reading.rows) }
    return RowPosition(
      line: point.row, offset: segment(ofColumn: point.column, line: point.row) + reading.rows)
  }

  // MARK: - 見えている範囲

  /// 縦の位置 `y`（端を越えていれば端に収めたもの）で先頭に見えている所（表示の単位）——文書の行の中なら隠れている割合を
  /// 0…1 に収める（`lineCount` 行の文書）。
  func firstUnit(atY position: Double, lineCount: Int) -> Double {
    switch item(atY: position) {
    case .line(let raw, let rawSegment):
      let line = min(raw, max(0, lineCount - 1))
      let segment = line < raw ? max(0, height(ofLine: line) - 1) : rawSegment
      let top = y(ofSegment: segment, line: line)
      return unit(ofLine: line) + Double(segment)
        + min(max((position - top) / lineHeight, 0), 1)
    case .block(let index):
      return unit(ofBlock: index) + (position - top(ofBlock: index)) / lineHeight
    case .band(let index):
      return unit(ofBand: index) + (position - top(ofBand: index)) / lineHeight
    }
  }
}
