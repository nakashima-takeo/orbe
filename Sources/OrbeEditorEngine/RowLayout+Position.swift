import Foundation
import OrbeEditorCore

/// 縦の並びの中の位置・見えている範囲（→ `RowLayout`）。
extension RowLayout {
  /// 文書の行 `line` の中で、位置 `column`（行頭からの描く単位）を含む段（→ `WrappedLine.segment`）。
  func segment(containing column: Int, line: Int, upstream: Bool = false) -> Int {
    wrap(ofLine: line)?.segment(containing: column, upstream: upstream) ?? 0
  }

  /// 文書の行 `line` の段の下端（表示の単位。行の下の差し込みは含めない）。
  func unit(endOfLine line: Int) -> Double { unit(ofLine: line) + Double(segments(ofLine: line)) }

  /// y にある項目。文書の行は範囲に収めない——先頭より上は負の行、最後の項目より下は行数以上の行（どちらも段 0）。項目と
  /// 段の上端のわずかに上は、その項目・段とみなす——上端に置いた y が、行と y の間の丸め（表示の単位との行き来・端数の
  /// 高さの累積）で上の項目に化けない。y から項目・行・位置を引く道はどれもここを通る。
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
    let unit = Int(((y - prefix[low] * scale) / (lineHeight * scale)).rounded(.down))
    guard let wraps = wrapping?.lines else { return .line(unit, segment: 0) }
    let found = wraps.line(atHeight: unit)
    return .line(found.line, segment: found.offset)
  }

  /// y にある文書の行。塊の上なら次の文書の行（最終行の後の塊なら行数）。範囲に収めない。
  func line(atY y: Double, scale: Double = 1) -> Int {
    switch item(atY: y, scale: scale) {
    case .line(let line, _): line
    case .block(let index): boundaries[index]
    }
  }

  /// y の範囲 `from...to` に掛かる文書の行（行数 `lineCount` の文書。無ければ nil）。
  func lines(from: Double, to: Double, lineCount: Int, scale: Double = 1) -> ClosedRange<Int>? {
    let first = max(0, line(atY: from, scale: scale))
    let last: Int
    switch item(atY: to, scale: scale) {
    case .line(let line, _): last = min(lineCount - 1, line)
    case .block(let index): last = min(lineCount - 1, boundaries[index] - 1)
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
  /// 下の文書の行（最終行の後の塊なら行数）と、その上端からの負の段。段の境のわずかに上は境の段とみなす（`item(atY:)` と同じ許容）。
  func position(atY y: Double, lineCount: Int) -> RowPosition {
    switch item(atY: y) {
    case .line(let line, let segment):
      guard line >= 0 else { return RowPosition(line: 0) }
      let last = max(0, lineCount - 1)
      guard line <= last else {
        return RowPosition(line: last, offset: height(ofLine: last) - 1)
      }
      return RowPosition(line: line, offset: segment)
    case .block(let index):
      let line = boundaries[index]
      let offset = (y / lineHeight + Self.slack - unit(ofLine: line)).rounded(.down)
      return RowPosition(line: line, offset: Int(offset))
    }
  }

  /// 位置の上端（表示の単位。`lineCount` 行の文書）。行は `0...lineCount` に収め、行の中の段は行の高さで、差し込みの中を
  /// 指す負の段は、その差し込みの頭で止める。
  func unit(of position: RowPosition, lineCount: Int) -> Double {
    let line = min(max(0, position.line), lineCount)
    let top = unit(ofLine: line)
    guard position.offset < 0 else {
      let height = line < lineCount ? height(ofLine: line) : 1
      return top + Double(min(position.offset, height - 1))
    }
    let inserted = (prefix[blocks(above: line)] - prefix[blocks(above: line - 1)]) / lineHeight
    return top + max(Double(position.offset), -inserted)
  }

  // MARK: - 見えている範囲

  /// 縦の位置 `y`（端を越えていれば端に収めたもの）で先頭に見えている所（表示の単位）——文書の行の中なら隠れている割合を
  /// 0…1 に収める（`lineCount` 行の文書）。
  func firstUnit(atY position: Double, lineCount: Int) -> Double {
    switch item(atY: position) {
    case .line(let raw, let rawSegment):
      let line = min(raw, max(0, lineCount - 1))
      let segment = line < raw ? height(ofLine: line) - 1 : rawSegment
      let top = y(ofSegment: segment, line: line)
      return unit(ofLine: line) + Double(segment)
        + min(max((position - top) / lineHeight, 0), 1)
    case .block(let index):
      return unit(ofBlock: index) + (position - top(ofBlock: index)) / lineHeight
    }
  }
}
