import CoreText
import Foundation
import OrbeEditorCore

struct CaretMap: Sendable {
  struct Run: Sendable {
    let range: Range<Int>
    let rightToLeft: Bool
  }

  private let primary: [Float]
  private let secondary: [Float]
  let runs: [Run]
  let width: CGFloat

  init(_ line: CTLine, width: CGFloat) {
    let count = CTLineGetStringRange(line).length
    var leading = [Float](repeating: .nan, count: count)
    var trailing = [Float](repeating: .nan, count: count)
    CTLineEnumerateCaretOffsets(line) { offset, index, isLeading, _ in
      guard index >= 0, index < count else { return }
      if isLeading { leading[index] = Float(offset) } else { trailing[index] = Float(offset) }
    }
    var primary = [Float](repeating: .nan, count: count + 1)
    var secondary = [Float](repeating: .nan, count: count + 1)
    for i in 0...count {
      primary[i] = i == 0 ? (count > 0 ? leading[0] : 0) : trailing[i - 1]
      secondary[i] = i == count ? (count > 0 ? trailing[count - 1] : 0) : leading[i]
    }
    var next = Float(width)
    for i in stride(from: count, through: 0, by: -1) {
      if primary[i].isNaN { primary[i] = secondary[i].isNaN ? next : secondary[i] }
      if secondary[i].isNaN { secondary[i] = primary[i] }
      next = primary[i]
    }
    self.primary = primary
    self.secondary = secondary
    runs = (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).map { run in
      let range = CTRunGetStringRange(run)
      return Run(
        range: range.location..<range.location + range.length,
        rightToLeft: CTRunGetStatus(run).contains(.rightToLeft))
    }
    self.width = width
  }

  init(ascii xs: [CGFloat], width: CGFloat) {
    let edges = xs.map(Float.init) + [Float(width)]
    primary = edges
    secondary = edges
    runs = xs.isEmpty ? [] : [Run(range: 0..<xs.count, rightToLeft: false)]
    self.width = width
  }

  var count: Int { primary.count - 1 }

  func x(at offset: ShownOffset) -> CGFloat {
    offset.index > count ? width : CGFloat(primary[max(0, offset.index)])
  }

  func segments(in range: Range<ShownOffset>) -> [ClosedRange<CGFloat>] {
    let from = max(0, range.lowerBound.index)
    let to = min(range.upperBound.index, count)
    var result: [ClosedRange<CGFloat>] = []
    for run in runs {
      let lower = max(from, run.range.lowerBound)
      let upper = min(to, run.range.upperBound)
      guard lower < upper else { continue }
      let a = CGFloat(secondary[lower])
      let b = CGFloat(primary[upper])
      let segment = min(a, b)...max(a, b)
      if let last = result.last, segment.lowerBound <= last.upperBound {
        result[result.count - 1] = last.lowerBound...max(last.upperBound, segment.upperBound)
      } else {
        result.append(segment)
      }
    }
    return result
  }
}

extension CTLine {
  func offset(nearestX x: CGFloat) -> ShownOffset {
    ShownOffset(max(0, CTLineGetStringIndexForPosition(self, CGPoint(x: x, y: 0))))
  }
}
