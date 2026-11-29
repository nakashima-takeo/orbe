import Foundation
import OrbeEditorCore

/// 差し込んだ行の段——塊の中の行の上端・y にある行と段・行の折り返し。どれも折り返しの状態の差し込んだ行の木を引く（木の
/// 深さに比例）。折り返さない面では、差し込んだ行はどれも 1 段。
extension RowLayout {
  /// 塊 `block` の中の、差し込んだ行 `line` より上の段の数（折り返さなければ `line`）。
  func insertedSegments(before line: Int, inBlock block: Int) -> Int {
    guard let inserted = wrapping?.inserted else { return line }
    let start = insertedStarts[block]
    return inserted.segments(before: start + line) - inserted.segments(before: start)
  }

  /// 塊 `block`（差し込んだ行 `lines` 行の列）の段の合計。
  func segments(inBlock block: Int, lines: Int) -> Int {
    insertedSegments(before: lines, inBlock: block)
  }

  /// 塊 `block` の中の差し込んだ行 `line` の折り返し（1 段の行なら nil）。
  func wrap(ofInserted line: Int, inBlock block: Int) -> WrappedLine? {
    wrapping?.inserted.wrap(ofLine: insertedStarts[block] + line)
  }

  /// 塊 `block` の中の差し込んだ行 `line` の段の数。
  func segments(ofInserted line: Int, inBlock block: Int) -> Int {
    wrap(ofInserted: line, inBlock: block)?.segments ?? 1
  }

  /// 差し込んだ行の列の塊 `block` の、y にある差し込んだ行とその中の段（塊の行と段に収める）。段の上端のわずかに上は、その
  /// 段とみなす（`item(atY:)` と同じ許容）。
  func inserted(atY y: Double, block: Int, scale: Double = 1) -> (line: Int, segment: Int) {
    guard case .lines(let lines) = contents[block], !lines.isEmpty else { return (0, 0) }
    let total = segments(inBlock: block, lines: lines.count)
    let raw = ((y - top(ofBlock: block, scale: scale)) / (lineHeight * scale) + Self.slack)
      .rounded(.down)
    let local = min(max(0, Int(raw)), total - 1)
    return inserted(atSegment: local, block: block)
  }

  /// 差し込んだ行の列の塊 `block` の、上から `segment` 番目の段の行と、その中の段。
  func inserted(atSegment segment: Int, block: Int) -> (line: Int, segment: Int) {
    guard let inserted = wrapping?.inserted else { return (segment, 0) }
    let start = insertedStarts[block]
    let found = inserted.line(atSegment: inserted.segments(before: start) + segment)
    return (found.line - start, found.segment)
  }
}
