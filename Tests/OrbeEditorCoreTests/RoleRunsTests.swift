import Foundation
import XCTest

@testable import OrbeEditorCore

final class RoleRunsTests: XCTestCase {
  private func perUnit(_ runs: RoleRuns) -> [SyntaxRole?] {
    var result = [SyntaxRole?](repeating: nil, count: runs.length)
    for span in runs.roles(in: NSRange(location: 0, length: runs.length)) {
      for offset in span.range.location..<NSMaxRange(span.range) { result[offset] = span.role }
    }
    return result
  }

  private func runs(_ spans: [HighlightSpan], length: Int) -> RoleRuns {
    var runs = RoleRuns(length: length)
    runs.replace(NSRange(location: 0, length: length), with: spans)
    return runs
  }

  private func span(_ location: Int, _ length: Int, _ role: SyntaxRole) -> HighlightSpan {
    HighlightSpan(range: NSRange(location: location, length: length), role: role)
  }

  func testRolesAreClippedToTheRangeAndCoalesced() {
    let runs = runs([span(0, 3, .keyword), span(3, 2, .keyword), span(8, 4, .string)], length: 14)
    XCTAssertEqual(
      runs.roles(in: NSRange(location: 0, length: 14)),
      [
        HighlightSpan(range: NSRange(location: 0, length: 5), role: .keyword),
        HighlightSpan(range: NSRange(location: 8, length: 4), role: .string),
      ])
    XCTAssertEqual(
      runs.roles(in: NSRange(location: 4, length: 5)),
      [
        HighlightSpan(range: NSRange(location: 4, length: 1), role: .keyword),
        HighlightSpan(range: NSRange(location: 8, length: 1), role: .string),
      ])
  }

  func testCursorMatchesTheRolesWhetherOffsetsGoForwardOrBack() {
    let runs = runs([span(0, 3, .keyword), span(5, 2, .type), span(12, 1, .string)], length: 16)
    let expected = perUnit(runs)
    let offsets = Array(0...7) + [15, 14, 13, 12, 11, 10, 9, 8] + [2, 6, 12, 16, 20]
    var cursor = runs.cursor(from: 0)
    for offset in offsets {
      XCTAssertEqual(
        cursor.role(at: offset), offset < expected.count ? expected[offset] : nil, "オフセット \(offset)"
      )
    }
    var late = runs.cursor(from: 6)
    XCTAssertEqual(late.role(at: 6), .type, "途中から始める")
    XCTAssertEqual(late.role(at: 1), .keyword, "始めた位置より前へ戻る")
    let many = self.runs(
      (0..<200).map { span($0 * 3, 1, $0.isMultiple(of: 2) ? .keyword : .string) }, length: 600)
    let expectedMany = perUnit(many)
    var far = many.cursor(from: 0)
    for offset in [0, 3, 450, 451, 453, 9, 599] {
      XCTAssertEqual(far.role(at: offset), expectedMany[offset], "遠くへ飛んだ先 \(offset)")
    }
    var ranged = runs.cursor(from: 0)
    XCTAssertEqual(ranged.run(at: 6).range, 5..<7, "連なりの区間")
    XCTAssertEqual(ranged.run(at: 9).role, nil)
  }

  func testRandomEditsMatchAPerUnitReference() {
    var generator = SeededGenerator(seed: 11)
    let roles: [SyntaxRole?] = [nil, .keyword, .string, .comment]
    var reference = [SyntaxRole?](repeating: nil, count: 50)
    var runs = RoleRuns(length: 50)
    for _ in 0..<800 {
      let location = Int.random(in: 0...reference.count, using: &generator)
      let length = Int.random(in: 0...min(12, reference.count - location), using: &generator)
      if Bool.random(using: &generator) {
        let inserted = Int.random(in: 0...12, using: &generator)
        let role: SyntaxRole?
        if location > 0 {
          role = reference[location - 1]
        } else {
          role = location + length < reference.count ? reference[location + length] : nil
        }
        reference.replaceSubrange(
          location..<(location + length), with: [SyntaxRole?](repeating: role, count: inserted))
        runs.apply(
          TextEdit(
            range: NSRange(location: location, length: length),
            replacement: String(repeating: "x", count: inserted)))
      } else {
        guard length > 0 else { continue }
        let role = roles.randomElement(using: &generator)!
        var changed = IndexSet()
        for offset in location..<(location + length) where reference[offset] != role {
          changed.insert(offset)
        }
        reference.replaceSubrange(
          location..<(location + length), with: [SyntaxRole?](repeating: role, count: length))
        let reported = runs.replace(
          NSRange(location: location, length: length),
          with: role.map {
            [HighlightSpan(range: NSRange(location: location, length: length), role: $0)]
          }
            ?? [])
        XCTAssertEqual(reported, changed, "役割が変わった字だけを返す")
      }
      XCTAssertEqual(perUnit(runs), reference)
    }
  }

  func testTheLogKeepsEditsAfterTheDiscardedVersion() {
    var log = EditLog()
    for index in 0..<5 {
      _ = log.append(
        TextEdit(range: NSRange(location: index, length: 0), replacement: "x"),
        at: EditSpan(
          start: TextPoint(row: 0, column: index), oldEnd: TextPoint(row: 0, column: index),
          newEnd: TextPoint(row: 0, column: index + 1)))
    }
    XCTAssertEqual(log.version, 5)
    XCTAssertEqual(log.edits(since: 2)?.map(\.version), [3, 4, 5])
    XCTAssertEqual(log.edits(since: 5)?.count, 0)
    log.discard(through: 3)
    XCTAssertNil(log.edits(since: 2), "捨てた版")
    XCTAssertEqual(log.edits(since: 3)?.map(\.version), [4, 5])
  }
}
