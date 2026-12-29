import Foundation
import XCTest

@testable import OrbeEditorCore

extension SyntaxLayersTests {
  func testCrumbledRolesDoNotDependOnWhereTheRangeIsCut() throws {
    var source = String(repeating: "let a = b + 1 // c\n", count: 500)
    source += "let v = f(\n"
    source += String(repeating: "let a = b + 1 // c\n", count: 950)
    source += "/*\n" + String(repeating: "note\n", count: 5_800) + "*/\n"
    source += String(repeating: "let a = b + 1 // c\n", count: 1_200)
    let layers = try parsed(source, .swift)
    let text = TextRope(source)
    XCTAssertEqual(layers.allLayers.first?.layer.tree?.hasError, true, "前提: 誤りを含む")
    let whole = layers.roles(in: NSRange(location: 0, length: text.length))
    var mismatches: [Int] = []
    for start in stride(from: 0, to: text.length, by: 1009) {
      let range = NSRange(location: start, length: min(5000, text.length - start))
      let expected = whole.compactMap { span -> HighlightSpan? in
        let clipped = NSIntersectionRange(span.range, range)
        return clipped.length > 0 ? HighlightSpan(range: clipped, role: span.role) : nil
      }
      if layers.roles(in: range) != expected { mismatches.append(start) }
    }
    XCTAssertEqual(mismatches, [], "区間の切り方で答えが変わった")
  }

  func testAHealthyTreeColorsAConstructLargerThanTheMargin() throws {
    let comment = "/*\n" + String(repeating: "note\n", count: 20_000) + "*/\n"
    let source = "let a = 1\n" + comment + "let b = 2\n"
    let layers = try parsed(source, .swift)
    XCTAssertEqual(layers.allLayers.first?.layer.tree?.hasError, false, "前提: 誤りを含まない")
    let middle = source.utf16.count / 2
    XCTAssertGreaterThan(middle - 10, SyntaxLayers.block + SyntaxLayers.margin, "前提: 余白を超える")
    XCTAssertEqual(
      layers.roles(in: NSRange(location: middle, length: 4)).map(\.role), [.comment])
  }
}
