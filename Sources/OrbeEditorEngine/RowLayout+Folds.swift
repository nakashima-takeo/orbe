import Foundation
import OrbeEditorCore

/// 畳み——高さ 0 にする文書の行の範囲（→ `SurfaceRows.folds`）。折り返しの木は畳んだ行の段も数えたまま持ち、行 ↔ y の式は
/// 「畳まなければ在った高さ」から、その行より上の畳んだ行の分を引いて出す。畳みより上の畳んだ行の高さの累計
/// （`foldedBefore`）は、畳んだ行の高さか畳みの行の数が変わるときだけ出し直す——見えている行の打鍵は、畳みの始まりと
/// 終わりをずらすだけで、折り返しの木を読まない。
extension RowLayout {
  /// 畳みを持つ（編集で空になった畳みだけでも持つ）。
  var hasFolds: Bool { !foldStarts.isEmpty }

  /// 畳みの数（置いた配列の数）。
  var foldCount: Int { foldStarts.count }

  /// 畳み `index` の行の範囲。
  func fold(_ index: Int) -> Range<Int> { foldStarts[index]..<foldEnds[index] }

  /// 文書の行 `line` を含む畳みの添字（畳まれていなければ nil）。
  func fold(containing line: Int) -> Int? {
    let count = Self.count(foldStarts, atOrBelow: line)
    guard count > 0, line < foldEnds[count - 1] else { return nil }
    return count - 1
  }

  /// 文書の行 `line` より上の畳んだ行が、畳まなければ占めていた高さの合計。
  func foldedHeight(before line: Int) -> Int {
    let count = Self.count(foldStarts, atOrBelow: line)
    guard count > 0 else { return 0 }
    let last = count - 1
    guard line < foldEnds[last] else { return foldedBefore[count] }
    return foldedBefore[last] + unfoldedHeight(before: line)
      - unfoldedHeight(before: foldStarts[last])
  }

  /// 文書の行の範囲 `lines` に掛かるか接する畳みがあるか（どれかの畳みの行の数か畳んだ行の高さが、その行の編集で
  /// 変わりうるか）。
  func foldsTouch(_ lines: ClosedRange<Int>) -> Bool {
    guard hasFolds else { return false }
    let index = Self.count(foldEnds.count, atOrBelow: lines.lowerBound - 1) { foldEnds[$0] }
    return index < foldStarts.count && foldStarts[index] <= lines.upperBound
  }

  /// 上から高さ `unit`（畳んだ行を高さ 0 とする、文書の行だけの高さ）の所にある文書の行と、その行の上端からの高さ。
  func line(atHeight unit: Int) -> (line: Int, offset: Int) {
    var height = unit
    if hasFolds, unit >= 0 {
      // 上端（畳んだ後の高さ）が `unit` 以下の畳みは、どれも `unit` より上にある。
      let above = Self.count(foldStarts.count, atOrBelow: unit) {
        unfoldedHeight(before: foldStarts[$0]) - foldedBefore[$0]
      }
      height = unit + foldedBefore[above]
    }
    guard let wraps = wrapping?.lines else { return (height, 0) }
    return wraps.line(atHeight: height)
  }

  /// キャレットを着ける見えている行——文書の行 `line`（`lineCount` 行の文書）が畳まれていれば、`step`（正なら下、負なら上）
  /// へ進んだ先の最初の見えている行。進む先に見えている行が無ければ、反対の向きの最初の見えている行（どちらにも無ければ
  /// `line`）。畳まれていなければ `line`。
  func landing(_ line: Int, toward step: Int, lineCount: Int) -> Int {
    guard hasFolds, fold(containing: line) != nil else { return line }
    return visible(from: line, toward: step, lineCount: lineCount)
      ?? visible(from: line, toward: -step, lineCount: lineCount) ?? line
  }

  /// 文書の行 `line` から `step` の向きに、畳みを飛び越えて最初に在る見えている行（文書の外へ出れば nil）。
  private func visible(from line: Int, toward step: Int, lineCount: Int) -> Int? {
    var line = line
    while let index = fold(containing: line) {
      line = step > 0 ? foldEnds[index] : foldStarts[index] - 1
    }
    return (0..<lineCount).contains(line) ? line : nil
  }

  /// 文書の行の範囲 `lines` のうち、畳まれていない行が続く範囲の配列（上から）。畳みが無ければ `lines` 1 つ。
  func visibleRuns(in lines: ClosedRange<Int>) -> [ClosedRange<Int>] {
    guard hasFolds else { return [lines] }
    var runs: [ClosedRange<Int>] = []
    var next = lines.lowerBound
    var index = Self.count(foldEnds.count, atOrBelow: next) { foldEnds[$0] }
    while next <= lines.upperBound {
      while index < foldStarts.count, foldEnds[index] <= next { index += 1 }
      if index < foldStarts.count, foldStarts[index] <= next {
        next = foldEnds[index]
        continue
      }
      let end =
        index < foldStarts.count
        ? min(lines.upperBound, foldStarts[index] - 1) : lines.upperBound
      runs.append(next...end)
      next = end + 1
    }
    return runs
  }
}
