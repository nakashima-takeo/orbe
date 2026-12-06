import Foundation
import OrbeEditorCore

/// 差し込んだ行の高さと段——塊の中の行の上端・y にある行と段・行の折り返し。どれも折り返しの状態の差し込んだ行の木を引く
/// （木の深さに比例）。折り返さない面では、差し込んだ行はどれも 1 段で高さ 1。
extension RowLayout {
  /// 差し込んだ行が指す出どころの添字と行。
  struct InsertedRef: Equatable, Sendable {
    var source: Int
    var line: Int
  }

  /// 差し込んだ行（塊をまたいで上から）が指す出どころの添字と行（何も指さない行は nil）。
  var insertedSources: [InsertedRef?] {
    var sources: [InsertedRef?] = []
    sources.reserveCapacity(insertedCount)
    for case .lines(let lines) in contents {
      for line in lines {
        sources.append(line.line.map { InsertedRef(source: line.source, line: $0) })
      }
    }
    return sources
  }

  /// 上から `index` 番目の差し込んだ行（塊をまたいで数える）を持つ塊の境（その行が無ければ nil）。
  func boundary(ofInserted index: Int) -> Int? {
    guard index >= 0, index < insertedCount else { return nil }
    return boundaries[Self.count(insertedStarts, atOrBelow: index) - 1]
  }

  /// 塊 `block` の中の、差し込んだ行 `line` より上の行の高さの合計（行高を 1 とする。折り返さなければ `line`）。
  func insertedHeight(before line: Int, inBlock block: Int) -> Int {
    guard let inserted = wrapping?.inserted else { return line }
    let start = insertedStarts[block]
    return inserted.height(before: start + line) - inserted.height(before: start)
  }

  /// 塊 `block`（差し込んだ行 `lines` 行の列）の行の高さの合計。
  func height(inBlock block: Int, lines: Int) -> Int {
    insertedHeight(before: lines, inBlock: block)
  }

  /// 塊 `block` の中の差し込んだ行 `line` の高さ（行高を 1 とする。段の数以上）。
  func height(ofInserted line: Int, inBlock block: Int) -> Int {
    wrapping?.inserted.height(ofLine: insertedStarts[block] + line) ?? 1
  }

  /// 塊 `block` の中の差し込んだ行 `line` の折り返し（1 段の行なら nil）。
  func wrap(ofInserted line: Int, inBlock block: Int) -> WrappedLine? {
    wrapping?.inserted.wrap(ofLine: insertedStarts[block] + line)
  }

  /// 塊 `block` の中の差し込んだ行 `line` の段の数。
  func segments(ofInserted line: Int, inBlock block: Int) -> Int {
    wrap(ofInserted: line, inBlock: block)?.segments ?? 1
  }

  /// 差し込んだ行の列の塊 `block` の、y にある差し込んだ行と、その行の上端から何段下か（塊の行と高さに収める。行の段の数
  /// 以上になりうる）。段の上端のわずかに上は、その段とみなす（`item(atY:)` と同じ許容）。
  func inserted(atY y: Double, block: Int, scale: Double = 1) -> (line: Int, segment: Int) {
    guard case .lines(let lines) = contents[block], !lines.isEmpty else { return (0, 0) }
    let total = height(inBlock: block, lines: lines.count)
    let raw = ((y - top(ofBlock: block, scale: scale)) / (lineHeight * scale) + Self.slack)
      .rounded(.down)
    let local = min(max(0, Int(raw)), total - 1)
    return inserted(atHeight: local, block: block)
  }

  /// 差し込んだ行の列の塊 `block` の、上端から高さ `unit` の所にある行と、その行の上端から何段下か。
  func inserted(atHeight unit: Int, block: Int) -> (line: Int, segment: Int) {
    guard let inserted = wrapping?.inserted else { return (unit, 0) }
    let start = insertedStarts[block]
    let found = inserted.line(atHeight: inserted.height(before: start) + unit)
    return (found.line - start, found.offset)
  }
}
