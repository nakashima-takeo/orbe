import Foundation
import OrbeEditorCore

/// 畳み——描かない文書の行の範囲（→ `SurfaceRows.folds`）と、空でない畳み 1 つが占める帯。折り返しの木は畳んだ行の段も
/// 数えたまま持ち、行 ↔ y の式は「畳まなければ在った高さ」から、その行より上の畳んだ行の分を引き、帯の分を足して出す。
extension RowLayout {
  /// 畳みの始まりと終わりの行（置いた配列の順。昇順で重ならない。面自身の編集で空になった畳みも持つ）と、畳み `i` より前の
  /// 畳みの行が畳まなければ占めていた高さの合計（`foldedBefore[i]`。行高を 1 とする）と、畳み `i` より前の空でない畳みの数
  /// （`bandsBefore[i]`。帯の数）。累計の要素は畳みの数 + 1。累計は、行の範囲か畳んだ行の高さが変わった畳みの分だけ読み
  /// 直し（畳みごとに、折り返しの木から終わりと始まりより上の高さを 1 回ずつ引く）、後ろの畳みの累計は差のぶんずらす——
  /// 畳みに掛からず接しもしない行の編集は、畳みの始まりと終わりをずらすだけで、折り返しの木を読まない。
  struct Folds: Sendable {
    private(set) var starts: [Int] = []
    private(set) var ends: [Int] = []
    private(set) var foldedBefore: [Int] = [0]
    private(set) var bandsBefore: [Int] = [0]

    var count: Int { starts.count }

    /// 空でない畳みの数。
    var bandCount: Int { bandsBefore[bandsBefore.count - 1] }

    /// 畳み `index` の行の範囲。
    func range(_ index: Int) -> Range<Int> { starts[index]..<ends[index] }

    /// 畳みの行の範囲が、置いた配列の順に `folds` と同じか。
    func holds(_ folds: [Range<Int>]) -> Bool {
      guard folds.count == starts.count else { return false }
      for index in folds.indices
      where folds[index].lowerBound != starts[index] || folds[index].upperBound != ends[index] {
        return false
      }
      return true
    }

    /// 畳みを `folds` に置き直す。`height` は、畳みを数えない文書の行より上の高さ。`inherits`（文書の行の折り返しが置く前と
    /// 同じ）なら、行の範囲が同じまま置く前の先頭と末尾に続く畳みの高さを引き継ぎ、間の畳みだけを読む。
    mutating func replace(_ folds: [Range<Int>], inherits: Bool, height: (Int) -> Int) {
      let previous = self
      starts = folds.map(\.lowerBound)
      ends = folds.map(\.upperBound)
      let (count, old) = (folds.count, previous.count)
      var (head, tail) = (0, 0)
      if inherits {
        let common = min(count, old)
        while head < common, folds[head] == previous.range(head) { head += 1 }
        while tail < common - head, folds[count - 1 - tail] == previous.range(old - 1 - tail) {
          tail += 1
        }
      }
      foldedBefore = [0]
      bandsBefore = [0]
      foldedBefore.reserveCapacity(count + 1)
      bandsBefore.reserveCapacity(count + 1)
      for index in 0..<count {
        let folded: Int
        if index < head {
          folded = previous.folded(index)
        } else if index >= count - tail {
          folded = previous.folded(index - count + old)
        } else {
          folded = height(ends[index]) - height(starts[index])
        }
        foldedBefore.append(foldedBefore[index] + folded)
        bandsBefore.append(bandsBefore[index] + (starts[index] < ends[index] ? 1 : 0))
      }
    }

    /// 面自身の編集の束で、畳みの始まりと終わりをずらし（`shift`）、編集が掛かるか接した畳み `touched` を読み直す。値の
    /// 変わった畳みがあれば true。
    mutating func shift(_ shift: LineShift, settling touched: IndexSet, height: (Int) -> Int)
      -> Bool
    {
      var moved = shift.apply(to: &starts)
      if shift.apply(to: &ends) { moved = true }
      guard !touched.isEmpty else { return moved }
      settle(touched, height: height)
      return true
    }

    /// 畳み `indices` の高さと空かを読み直し、そこから後ろの累計を差のぶんずらす（差が無い所は書かない——累計は描く材料と
    /// 共有しているので、書くと列全体がコピーされる）。
    mutating func settle(_ indices: IndexSet, height: (Int) -> Int) {
      guard let first = indices.first else { return }
      var deltas: [Int: SIMD2<Int>] = [:]
      for index in indices {
        let delta = SIMD2(
          height(ends[index]) - height(starts[index]) - folded(index),
          (starts[index] < ends[index] ? 1 : 0) - (bandsBefore[index + 1] - bandsBefore[index]))
        if delta != .zero { deltas[index] = delta }
      }
      guard !deltas.isEmpty else { return }
      var shift = SIMD2<Int>.zero
      for index in first..<count {
        if let delta = deltas[index] { shift &+= delta }
        guard shift != .zero else { continue }
        foldedBefore[index + 1] += shift.x
        bandsBefore[index + 1] += shift.y
      }
    }

    /// 文書の行の範囲 `lines` に掛かるか接する畳みの添字の範囲（その行の編集で、行の数か畳んだ行の高さが変わりうる畳み）。
    func touching(_ lines: ClosedRange<Int>) -> Range<Int> {
      let from = RowLayout.count(ends.count, atOrBelow: lines.lowerBound - 1) { ends[$0] }
      return from..<max(from, RowLayout.count(starts, atOrBelow: lines.upperBound))
    }

    /// 畳み `index` の行が、畳まなければ占めていた高さ。
    private func folded(_ index: Int) -> Int { foldedBefore[index + 1] - foldedBefore[index] }
  }

  /// 畳みを持つ（編集で空になった畳みだけでも持つ）。
  var hasFolds: Bool { folds.count > 0 }

  /// 畳みの数（置いた配列の数）。
  var foldCount: Int { folds.count }

  /// 畳みの行の範囲が、置いた配列の順に `folds` と同じか。
  func holdsFolds(_ folds: [Range<Int>]) -> Bool { self.folds.holds(folds) }

  /// 畳み `index` の行の範囲。
  func fold(_ index: Int) -> Range<Int> { folds.range(index) }

  /// 帯を持つ（帯の高さがあり、空でない畳みがある）。
  var hasBands: Bool { bandHeight > 0 && folds.bandCount > 0 }

  /// 文書の行の範囲 `lines` の中の行を畳んだ畳みの添字。
  func folds(overlapping lines: ClosedRange<Int>) -> IndexSet {
    IndexSet(
      folds.touching(lines).filter {
        fold($0).overlaps(lines.lowerBound..<lines.upperBound + 1)
      })
  }

  /// 文書の行 `line` を含む畳みの添字（畳まれていなければ nil）。
  func fold(containing line: Int) -> Int? {
    let count = Self.count(folds.starts, atOrBelow: line)
    guard count > 0, line < folds.ends[count - 1] else { return nil }
    return count - 1
  }

  /// 文書の行 `line` より上の畳んだ行が、畳まなければ占めていた高さの合計。
  func foldedHeight(before line: Int) -> Int {
    let count = Self.count(folds.starts, atOrBelow: line)
    guard count > 0 else { return 0 }
    let last = count - 1
    guard line < folds.ends[last] else { return folds.foldedBefore[count] }
    return folds.foldedBefore[last] + unfoldedHeight(before: line)
      - unfoldedHeight(before: folds.starts[last])
  }

  /// 文書の行 `line` の上端より上にある帯の高さの合計（pt）——`line` 以前で終わる、空でない畳みの帯（畳んだ行の上端は、
  /// その畳みの帯の上端）。
  func bandSpace(beforeLine line: Int) -> Double {
    guard bandHeight > 0, hasFolds else { return 0 }
    return Double(folds.bandsBefore[Self.count(folds.ends, atOrBelow: line)]) * bandHeight
  }

  /// 境 `boundary` の塊の上端より上にある帯の高さの合計（pt）——境より前で始まる、空でない畳みの帯（畳みの始まりの境の
  /// 塊は帯の上、畳みの中と終わりの境の塊は帯の下）。
  func bandSpace(beforeBoundary boundary: Int) -> Double {
    guard bandHeight > 0, hasFolds else { return 0 }
    return Double(folds.bandsBefore[Self.count(folds.starts, atOrBelow: boundary - 1)])
      * bandHeight
  }

  /// 畳み `index` の帯の上端（畳みの最初の行の上端）。式は `y(ofLine:)` と同じ。ただし、畳みの最初の行より上の畳んだ高さと
  /// 帯の数は、畳み `index` より前の累計そのものなので、折り返しの木を引くのは 1 回だけで済む（帯を y で引く二分探索は、
  /// 畳みごとにこの式を引く）。
  func top(ofBand index: Int, scale: Double = 1) -> Double {
    let start = folds.starts[index]
    return Double(unfoldedHeight(before: start) - folds.foldedBefore[index]) * (lineHeight * scale)
      + (prefix[blocks(above: start)] + Double(folds.bandsBefore[index]) * bandHeight) * scale
  }

  /// 畳み `index` の帯の上端（表示の単位。`top(ofBand:)` を行高で割った値）。
  func unit(ofBand index: Int) -> Double {
    let start = folds.starts[index]
    return Double(unfoldedHeight(before: start) - folds.foldedBefore[index])
      + (prefix[blocks(above: start)] + Double(folds.bandsBefore[index]) * bandHeight) / lineHeight
  }

  /// 畳み `index` が帯を持つ（帯の高さがあり、畳みが空でない）。
  func hasBand(_ index: Int) -> Bool {
    bandHeight > 0 && folds.starts[index] < folds.ends[index]
  }

  /// y にある帯（無ければ nil）と、y より上にある帯の高さの合計（pt。`scale` を掛けない）。y は塊の上でないこと。
  func band(atY y: Double, scale: Double = 1) -> (band: Int?, above: Double) {
    guard hasBands else { return (nil, 0) }
    let above = Self.count(folds.count, atOrBelowY: y) { top(ofBand: $0, scale: scale) }
    guard above > 0 else { return (nil, 0) }
    let last = above - 1
    if hasBand(last), y < top(ofBand: last, scale: scale) + bandHeight * scale {
      return (last, 0)
    }
    return (nil, Double(folds.bandsBefore[above]) * bandHeight)
  }

  /// y の範囲 `from..<to` に掛かる畳みの添字（空の畳みを含む）。
  func bands(from: Double, to: Double, scale: Double = 1) -> Range<Int> {
    guard hasBands else { return 0..<0 }
    let first = Self.count(folds.count, atOrBelowY: from) {
      top(ofBand: $0, scale: scale) + bandHeight * scale
    }
    let end = Self.count(folds.count, atOrBelowY: to.nextDown) { top(ofBand: $0, scale: scale) }
    return first..<max(first, end)
  }

  /// 昇順の `count` 個の y（`yAt` で引く）の中で `y` 以下のものの数。
  static func count(_ count: Int, atOrBelowY y: Double, _ yAt: (Int) -> Double) -> Int {
    var low = 0
    var high = count
    while low < high {
      let mid = (low + high) / 2
      if yAt(mid) <= y { low = mid + 1 } else { high = mid }
    }
    return low
  }

  /// 上から高さ `unit`（畳んだ行を高さ 0 とする、文書の行だけの高さ）の所にある文書の行と、その行の上端からの高さ。
  func line(atHeight unit: Int) -> (line: Int, offset: Int) {
    var height = unit
    if hasFolds, unit >= 0 {
      // 上端（畳んだ後の高さ）が `unit` 以下の畳みは、どれも `unit` より上にある。
      let above = Self.count(folds.count, atOrBelow: unit) {
        unfoldedHeight(before: folds.starts[$0]) - folds.foldedBefore[$0]
      }
      height = unit + folds.foldedBefore[above]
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
      line = step > 0 ? folds.ends[index] : folds.starts[index] - 1
    }
    return (0..<lineCount).contains(line) ? line : nil
  }

  /// 文書の行の範囲 `lines` のうち、畳まれていない行が続く範囲の配列（上から）。畳みが無ければ `lines` 1 つ。
  func visibleRuns(in lines: ClosedRange<Int>) -> [ClosedRange<Int>] {
    guard hasFolds else { return [lines] }
    let (starts, ends) = (folds.starts, folds.ends)
    var runs: [ClosedRange<Int>] = []
    var next = lines.lowerBound
    var index = Self.count(ends.count, atOrBelow: next) { ends[$0] }
    while next <= lines.upperBound {
      while index < starts.count, ends[index] <= next { index += 1 }
      if index < starts.count, starts[index] <= next {
        next = ends[index]
        continue
      }
      let end =
        index < starts.count
        ? min(lines.upperBound, starts[index] - 1) : lines.upperBound
      runs.append(next...end)
      next = end + 1
    }
    return runs
  }
}
