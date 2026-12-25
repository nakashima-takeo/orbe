import Foundation
import OrbeEditorCore

extension RowLayout {
  struct Folds: Sendable {
    private(set) var starts: [Int] = []
    private(set) var ends: [Int] = []
    private(set) var foldedBefore: [Int] = [0]
    private(set) var bandsBefore: [Int] = [0]

    var count: Int { starts.count }

    var bandCount: Int { bandsBefore[bandsBefore.count - 1] }

    func range(_ index: Int) -> Range<Int> { starts[index]..<ends[index] }

    func holds(_ folds: [Range<Int>]) -> Bool {
      guard folds.count == starts.count else { return false }
      for index in folds.indices
      where folds[index].lowerBound != starts[index] || folds[index].upperBound != ends[index] {
        return false
      }
      return true
    }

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

    mutating func shift(_ shift: LineShift, settling touched: IndexSet, height: (Int) -> Int)
      -> Bool
    {
      var moved = shift.apply(to: &starts)
      if shift.apply(to: &ends) { moved = true }
      guard !touched.isEmpty else { return moved }
      settle(touched, height: height)
      return true
    }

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

    func touching(_ lines: ClosedRange<Int>) -> Range<Int> {
      let from = RowLayout.count(ends.count, atOrBelow: lines.lowerBound - 1) { ends[$0] }
      return from..<max(from, RowLayout.count(starts, atOrBelow: lines.upperBound))
    }

    private func folded(_ index: Int) -> Int { foldedBefore[index + 1] - foldedBefore[index] }
  }

  var hasFolds: Bool { folds.count > 0 }

  var foldCount: Int { folds.count }

  func holdsFolds(_ folds: [Range<Int>]) -> Bool { self.folds.holds(folds) }

  func fold(_ index: Int) -> Range<Int> { folds.range(index) }

  var hasBands: Bool { bandHeight > 0 && folds.bandCount > 0 }

  func folds(overlapping lines: ClosedRange<Int>) -> IndexSet {
    IndexSet(
      folds.touching(lines).filter {
        fold($0).overlaps(lines.lowerBound..<lines.upperBound + 1)
      })
  }

  func fold(containing line: Int) -> Int? {
    let count = Self.count(folds.starts, atOrBelow: line)
    guard count > 0, line < folds.ends[count - 1] else { return nil }
    return count - 1
  }

  func foldedHeight(before line: Int) -> Int {
    let count = Self.count(folds.starts, atOrBelow: line)
    guard count > 0 else { return 0 }
    let last = count - 1
    guard line < folds.ends[last] else { return folds.foldedBefore[count] }
    return folds.foldedBefore[last] + unfoldedHeight(before: line)
      - unfoldedHeight(before: folds.starts[last])
  }

  func bandSpace(beforeLine line: Int) -> Double {
    guard bandHeight > 0, hasFolds else { return 0 }
    return Double(folds.bandsBefore[Self.count(folds.ends, atOrBelow: line)]) * bandHeight
  }

  func bandSpace(beforeBoundary boundary: Int) -> Double {
    guard bandHeight > 0, hasFolds else { return 0 }
    return Double(folds.bandsBefore[Self.count(folds.starts, atOrBelow: boundary - 1)])
      * bandHeight
  }

  func top(ofBand index: Int, scale: Double = 1) -> Double {
    let start = folds.starts[index]
    return Double(unfoldedHeight(before: start) - folds.foldedBefore[index]) * (lineHeight * scale)
      + (prefix[blocks(above: start)] + Double(folds.bandsBefore[index]) * bandHeight) * scale
  }

  func unit(ofBand index: Int) -> Double {
    let start = folds.starts[index]
    return Double(unfoldedHeight(before: start) - folds.foldedBefore[index])
      + (prefix[blocks(above: start)] + Double(folds.bandsBefore[index]) * bandHeight) / lineHeight
  }

  func hasBand(_ index: Int) -> Bool {
    bandHeight > 0 && folds.starts[index] < folds.ends[index]
  }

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

  func bands(from: Double, to: Double, scale: Double = 1) -> Range<Int> {
    guard hasBands else { return 0..<0 }
    let first = Self.count(folds.count, atOrBelowY: from) {
      top(ofBand: $0, scale: scale) + bandHeight * scale
    }
    let end = Self.count(folds.count, atOrBelowY: to.nextDown) { top(ofBand: $0, scale: scale) }
    return first..<max(first, end)
  }

  static func count(_ count: Int, atOrBelowY y: Double, _ yAt: (Int) -> Double) -> Int {
    var low = 0
    var high = count
    while low < high {
      let mid = (low + high) / 2
      if yAt(mid) <= y { low = mid + 1 } else { high = mid }
    }
    return low
  }

  func line(atHeight unit: Int) -> (line: Int, offset: Int) {
    var height = unit
    if hasFolds, unit >= 0 {
      let above = Self.count(folds.count, atOrBelow: unit) {
        unfoldedHeight(before: folds.starts[$0]) - folds.foldedBefore[$0]
      }
      height = unit + folds.foldedBefore[above]
    }
    guard let wraps = wrapping?.lines else { return (height, 0) }
    return wraps.line(atHeight: height)
  }

  func landing(_ line: Int, toward step: Int, lineCount: Int) -> Int {
    guard hasFolds, fold(containing: line) != nil else { return line }
    return visible(from: line, toward: step, lineCount: lineCount)
      ?? visible(from: line, toward: -step, lineCount: lineCount) ?? line
  }

  private func visible(from line: Int, toward step: Int, lineCount: Int) -> Int? {
    var line = line
    while let index = fold(containing: line) {
      line = step > 0 ? folds.ends[index] : folds.starts[index] - 1
    }
    return (0..<lineCount).contains(line) ? line : nil
  }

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
