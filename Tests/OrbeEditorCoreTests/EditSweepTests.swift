import Foundation
import XCTest

@testable import OrbeEditorCore

final class EditSweepTests: XCTestCase {
  private static func trackOne(_ edit: TextEdit, _ ranges: [NSRange]) -> [NSRange] {
    ranges.compactMap { item in
      if NSMaxRange(item) <= edit.range.location { return item }
      if item.location >= NSMaxRange(edit.range) {
        return NSRange(location: item.location + edit.change, length: item.length)
      }
      return nil
    }
  }

  private static func trackOne(_ edit: TextEdit, _ set: IndexSet) -> IndexSet {
    let range = edit.range
    let end = NSMaxRange(range)
    let touches = set.intersects(integersIn: max(0, range.location - 1)..<(end + 1))
    var result = set
    result.remove(integersIn: range.location..<end)
    result.shift(startingAt: end, by: edit.change)
    if touches, edit.replacementLength > 0 {
      result.insert(integersIn: range.location..<(range.location + edit.replacementLength))
    }
    return result
  }

  private static func mapOne(_ edit: TextEdit, _ offset: Int) -> Int {
    if offset <= edit.range.location { return offset }
    if offset < NSMaxRange(edit.range) { return edit.range.location + edit.replacementLength }
    return offset + edit.change
  }

  private static func randomEdits(length: Int, _ generator: inout SeededGenerator) -> [TextEdit] {
    var edits: [TextEdit] = []
    var cursor = 0
    while cursor <= length, edits.count < 8 {
      let start = cursor + Int.random(in: 0...2, using: &generator)
      guard start <= length else { break }
      var removed = Int.random(in: 0...min(3, length - start), using: &generator)
      if let last = edits.last, last.range.length == 0, last.range.location == start, removed == 0 {
        guard start < length else { break }
        removed = 1
      }
      let inserted = Int.random(in: 0...3, using: &generator)
      guard removed > 0 || inserted > 0 else {
        cursor = start + 1
        continue
      }
      edits.append(
        TextEdit(
          range: NSRange(location: start, length: removed),
          replacement: String(repeating: "x", count: inserted)))
      cursor = start + removed
    }
    return edits
  }

  private static func randomRanges(length: Int, _ generator: inout SeededGenerator) -> [NSRange] {
    var ranges: [NSRange] = []
    var cursor = 0
    while cursor <= length {
      let start = cursor + Int.random(in: 0...3, using: &generator)
      guard start <= length else { break }
      let span = Int.random(in: 0...min(3, length - start), using: &generator)
      ranges.append(NSRange(location: start, length: span))
      cursor = start + max(1, span)
    }
    return ranges
  }

  func testSweepEqualsApplyingEditsOneByOneFromTheBack() {
    var generator = SeededGenerator(seed: 0x5157)
    for _ in 0..<2000 {
      let length = Int.random(in: 0...30, using: &generator)
      let edits = Self.randomEdits(length: length, &generator)
      let sweep = EditSweep(edits)
      let ranges = Self.randomRanges(length: length, &generator)
      let expectedRanges = edits.reversed().reduce(ranges) { Self.trackOne($1, $0) }
      XCTAssertEqual(sweep.track(ranges), expectedRanges, "\(edits) \(ranges)")
      var set = IndexSet()
      for range in Self.randomRanges(length: length, &generator) where range.length > 0 {
        set.insert(integersIn: range.location..<NSMaxRange(range))
      }
      let expectedSet = edits.reversed().reduce(set) { Self.trackOne($1, $0) }
      XCTAssertEqual(sweep.track(set), expectedSet, "\(edits) \(Array(set))")
      let offsets = (0..<6).map { _ in Int.random(in: 0...length, using: &generator) }
      let expectedOffsets = offsets.map { offset in
        edits.reversed().reduce(offset) { Self.mapOne($1, $0) }
      }
      XCTAssertEqual(sweep.map(offsets), expectedOffsets, "\(edits) \(offsets)")
    }
  }

  func testBatchesOfAppliedEditsEqualApplyingOneByOne() {
    var generator = SeededGenerator(seed: 0xba7c)
    for _ in 0..<1000 {
      var length = Int.random(in: 0...30, using: &generator)
      var applied: [TextEdit] = []
      for _ in 0..<Int.random(in: 1...4, using: &generator) {
        let edits = Self.randomEdits(length: length, &generator)
        applied += edits.reversed()
        length += edits.reduce(0) { $0 + $1.change }
      }
      let ranges = Self.randomRanges(length: 30, &generator)
      let expected = applied.reduce(ranges) { Self.trackOne($1, $0) }
      let swept = EditSweep.batches(applied: applied).reduce(ranges) { $1.track($0) }
      XCTAssertEqual(swept, expected, "\(applied) \(ranges)")
    }
  }

  func testSweepIsLinear() {
    let edits = (0..<10_000).map {
      TextEdit(range: NSRange(location: $0 * 100, length: 0), replacement: "x")
    }
    let ranges = (0..<10_000).map { NSRange(location: $0 * 100 + 50, length: 3) }
    let began = Date()
    let tracked = EditSweep(edits).track(ranges)
    XCTAssertLessThan(Date().timeIntervalSince(began), 0.5)
    XCTAssertEqual(tracked.last, NSRange(location: 999_950 + 10_000, length: 3))
  }

  func testSweepOfAdjoiningDeletionsIsLinear() {
    let edits = (0..<10_000).map {
      TextEdit(range: NSRange(location: $0, length: 1), replacement: "")
    }
    let began = Date()
    let mapped = EditSweep(edits).map(Array(0...10_000))
    XCTAssertLessThan(Date().timeIntervalSince(began), 0.5)
    XCTAssertEqual(Set(mapped), [0], "どの位置も消した区間の始まりへ寄る")
  }
}
