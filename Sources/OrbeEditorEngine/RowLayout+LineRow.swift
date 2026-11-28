import Foundation
import OrbeEditorCore

/// 差し込んだ行だけを数えた座標（`LineRow`）——行の前の塊の中の位置を、絵の差し込みと空きの高さを数えずに表す（絵の差し込みの
/// 高さが変わっても、同じ差し込んだ行を指す）。項目（文書の行か差し込んだ行）の中の段も持つ。
extension RowLayout {
  /// 位置 `position` を、差し込んだ行だけを数えた座標に直す（絵の差し込みと空きの高さを数えない）。位置が絵の差し込みか空きの
  /// 中なら、その下の差し込んだ行（無ければ文書の行）の頭。文書の行の中（段が 0 以上）ならその行の段。
  func lineRow(of position: RowPosition) -> LineRow {
    guard position.offset < 0 else {
      return LineRow(line: position.line, segment: position.offset)
    }
    let range = blocks(above: position.line - 1)..<blocks(above: position.line)
    let total = (prefix[range.upperBound] - prefix[range.lowerBound]) / lineHeight
    let lines = insertedLines(in: range)
    // 高さの和は別々の浮動小数の和なので、段の頭を少し越えた所とみなして、端数で上の段に化けないようにする。
    let fromTop = max(0, total + max(Double(position.offset), -total)) + Self.slack
    var (top, before) = (0.0, 0)
    for index in range {
      if case .lines(let run) = contents[index] {
        let segments = segments(inBlock: index, lines: run.count)
        if fromTop < top + Double(segments) {
          let found = inserted(atSegment: Int(fromTop - top), block: index)
          return LineRow(
            line: position.line, offset: before + found.line - lines, segment: found.segment)
        }
        top += Double(segments)
        before += run.count
      } else {
        let height = heights[index] / lineHeight
        if fromTop < top + height {
          return LineRow(line: position.line, offset: before - lines)
        }
        top += height
      }
    }
    return LineRow(line: position.line)
  }

  /// 差し込んだ行だけを数えた座標 `row` の位置（`lineRow(of:)` の逆）。差し込んだ行の番号が塊の差し込んだ行の数を超えれば、
  /// 塊の最初の差し込んだ行。段は項目の段の数で止める。段は行の上端からの整数の表示の単位なので、その段の中に入る最も上の
  /// 段にする。
  func position(ofLineRow row: LineRow) -> RowPosition {
    guard row.offset < 0 else {
      return RowPosition(line: row.line, offset: min(row.segment, segments(ofLine: row.line) - 1))
    }
    let offset = (unit(ofLineRow: row) - unit(ofLine: row.line) - Self.slack).rounded(.up)
    return RowPosition(line: row.line, offset: Int(offset))
  }

  /// 差し込んだ行だけを数えた座標 `row` の上端（表示の単位。端数の高さの絵の差し込みの下でも、その段の上端そのもの）。段は
  /// 項目の段の数で止める。
  func unit(ofLineRow row: LineRow) -> Double {
    guard row.offset < 0 else {
      return unit(ofLine: row.line) + Double(min(row.segment, segments(ofLine: row.line) - 1))
    }
    let range = blocks(above: row.line - 1)..<blocks(above: row.line)
    let head =
      unit(ofLine: row.line) - (prefix[range.upperBound] - prefix[range.lowerBound]) / lineHeight
    let count = insertedLines(in: range)
    let target = max(0, count + max(row.offset, -count))
    var (top, before) = (head, 0)
    for index in range {
      if case .lines(let run) = contents[index] {
        if target < before + run.count {
          let line = target - before
          let segment = min(row.segment, segments(ofInserted: line, inBlock: index) - 1)
          return top + Double(insertedSegments(before: line, inBlock: index) + segment)
        }
        top += Double(segments(inBlock: index, lines: run.count))
        before += run.count
      } else {
        top += heights[index] / lineHeight
      }
    }
    return unit(ofLine: row.line)
  }

  /// 座標 `row` が指す項目の折り返し（1 段の行なら nil）。
  func wrap(of row: LineRow) -> WrappedLine? {
    guard row.offset < 0 else { return wrap(ofLine: row.line) }
    guard let (block, line) = inserted(of: row) else { return nil }
    return wrap(ofInserted: line, inBlock: block)
  }

  /// 座標 `row`（`offset` が負）が指す差し込んだ行の塊と、塊の中の行（行の前に差し込んだ行が無ければ nil）。差し込んだ行の
  /// 番号が差し込んだ行の数を超えれば、最初の差し込んだ行。
  private func inserted(of row: LineRow) -> (block: Int, line: Int)? {
    let range = blocks(above: row.line - 1)..<blocks(above: row.line)
    let count = insertedLines(in: range)
    let target = max(0, count + max(row.offset, -count))
    var before = 0
    for index in range {
      guard case .lines(let run) = contents[index] else { continue }
      if target < before + run.count { return (index, target - before) }
      before += run.count
    }
    return nil
  }

  /// 差し込んだ行の列の塊 `block` の、上から `segment` 番目の段の行と、その中の段。
  private func inserted(atSegment segment: Int, block: Int) -> (line: Int, segment: Int) {
    guard let inserted = wrapping?.inserted else { return (segment, 0) }
    let start = insertedStarts[block]
    let found = inserted.line(atSegment: inserted.segments(before: start) + segment)
    return (found.line - start, found.segment)
  }

  /// 塊 `range` の差し込んだ行の数。
  private func insertedLines(in range: Range<Int>) -> Int {
    range.reduce(0) { count, index in
      if case .lines(let run) = contents[index] { return count + run.count }
      return count
    }
  }
}
