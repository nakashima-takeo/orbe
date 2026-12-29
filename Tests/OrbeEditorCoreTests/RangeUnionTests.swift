import Foundation
import XCTest

@testable import OrbeEditorCore

final class RangeUnionTests: XCTestCase {
  func testTheUnionIsAscendingWithOverlapsMerged() {
    let find = [NSRange(location: 0, length: 3), NSRange(location: 10, length: 3)]
    let project = [
      NSRange(location: 4, length: 2), NSRange(location: 11, length: 4),
      NSRange(location: 20, length: 1),
    ]
    XCTAssertEqual(
      RangeUnion.union(find, project),
      [
        NSRange(location: 0, length: 3), NSRange(location: 4, length: 2),
        NSRange(location: 10, length: 5), NSRange(location: 20, length: 1),
      ])
    XCTAssertEqual(RangeUnion.union(project, find), RangeUnion.union(find, project))
    XCTAssertEqual(RangeUnion.union([], project), project)
    XCTAssertEqual(RangeUnion.union(find, []), find)
  }
}
