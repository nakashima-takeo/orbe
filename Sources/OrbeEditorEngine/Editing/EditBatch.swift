import Foundation
import OrbeEditorCore

struct EditBatch: Equatable, Sendable {
  let edits: [TextEdit]

  static let empty = EditBatch([])

  init(_ edits: [TextEdit]) {
    self.edits = edits.sorted { $0.range.location < $1.range.location }
  }

  var isEmpty: Bool { edits.isEmpty }

  var newRanges: [NSRange] {
    var delta = 0
    return edits.map { edit in
      defer { delta += edit.change }
      return NSRange(location: edit.range.location + delta, length: edit.replacementLength)
    }
  }

  func applied(to text: TextRope) -> TextRope {
    var result = text
    for edit in edits.reversed() { result.replace(edit.range, with: edit.replacement) }
    return result
  }

  func inverse(of text: TextRope) -> EditBatch {
    EditBatch(
      zip(edits, newRanges).map { edit, range in
        TextEdit(range: range, replacement: text.units(in: edit.range))
      })
  }

  func map(_ offset: Int) -> Int {
    map([offset])[0]
  }

  func map(_ offsets: [Int]) -> [Int] {
    EditSweep(edits).map(offsets)
  }

  var shiftingPast: (Int) -> Int {
    let edits = edits
    let ends = edits.map { NSMaxRange($0.range) }
    let replaced = newRanges
    var sums = [0]
    sums.reserveCapacity(edits.count + 1)
    for edit in edits { sums.append(sums[sums.count - 1] + edit.change) }
    return { offset in
      var low = 0
      var high = ends.count
      while low < high {
        let mid = (low + high) / 2
        if ends[mid] <= offset { low = mid + 1 } else { high = mid }
      }
      if low < edits.count, edits[low].range.location < offset { return NSMaxRange(replaced[low]) }
      return offset + sums[low]
    }
  }

  func then(_ next: EditBatch, result: TextRope) -> EditBatch {
    guard !isEmpty else { return next }
    guard !next.isEmpty else { return self }
    let mine = newRanges
    let regions = Self.merge(mine, next.edits.map(\.range))
    var back = BackSweep(edits: edits, newRanges: mine)
    var through = ThroughSweep(edits: next.edits)
    var composed: [TextEdit] = []
    composed.reserveCapacity(regions.count)
    for region in regions {
      let start = back.start(region.location)
      let end = back.end(NSMaxRange(region))
      let resultStart = through.start(region.location)
      let resultEnd = through.end(NSMaxRange(region))
      composed.append(
        TextEdit(
          range: NSRange(location: start, length: end - start),
          replacement: result.units(
            in: NSRange(location: resultStart, length: resultEnd - resultStart))))
    }
    return EditBatch(composed)
  }

  private static func merge(_ a: [NSRange], _ b: [NSRange]) -> [NSRange] {
    var merged: [NSRange] = []
    merged.reserveCapacity(a.count + b.count)
    var i = 0
    var j = 0
    while i < a.count || j < b.count {
      let range: NSRange
      if j >= b.count || (i < a.count && a[i].location <= b[j].location) {
        range = a[i]
        i += 1
      } else {
        range = b[j]
        j += 1
      }
      if let last = merged.last, range.location <= NSMaxRange(last) {
        merged[merged.count - 1] = NSUnionRange(last, range)
      } else {
        merged.append(range)
      }
    }
    return merged
  }

  private struct BackSweep {
    let edits: [TextEdit]
    let newRanges: [NSRange]
    private var startIndex = 0
    private var startDelta = 0
    private var endIndex = 0
    private var endDelta = 0

    init(edits: [TextEdit], newRanges: [NSRange]) {
      self.edits = edits
      self.newRanges = newRanges
    }

    mutating func start(_ offset: Int) -> Int {
      while startIndex < edits.count, newRanges[startIndex].location < offset {
        startDelta += edits[startIndex].change
        startIndex += 1
      }
      if startIndex < edits.count, newRanges[startIndex].location == offset {
        return edits[startIndex].range.location
      }
      return offset - startDelta
    }

    mutating func end(_ offset: Int) -> Int {
      while endIndex < edits.count, NSMaxRange(newRanges[endIndex]) <= offset {
        endDelta += edits[endIndex].change
        endIndex += 1
      }
      if endIndex > 0, NSMaxRange(newRanges[endIndex - 1]) == offset {
        return NSMaxRange(edits[endIndex - 1].range)
      }
      return offset - endDelta
    }
  }

  private struct ThroughSweep {
    let edits: [TextEdit]
    private var startIndex = 0
    private var startDelta = 0
    private var endIndex = 0
    private var endDelta = 0

    init(edits: [TextEdit]) {
      self.edits = edits
    }

    mutating func start(_ offset: Int) -> Int {
      while startIndex < edits.count, NSMaxRange(edits[startIndex].range) < offset {
        startDelta += edits[startIndex].change
        startIndex += 1
      }
      return offset + startDelta
    }

    mutating func end(_ offset: Int) -> Int {
      while endIndex < edits.count, edits[endIndex].range.location <= offset {
        endDelta += edits[endIndex].change
        endIndex += 1
      }
      return offset + endDelta
    }
  }
}
