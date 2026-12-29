import XCTest

@testable import OrbeEditorCore

final class CaptureRoleMapTests: XCTestCase {
  func testLongestPrefixWinsAndUnmappedNamesArePlain() {
    XCTAssertEqual(
      CaptureRoleMap.role(for: "keyword.function"), .keyword, "表に無い枝は親の keyword")
    XCTAssertEqual(
      CaptureRoleMap.role(for: "keyword.conditional.ternary"), .keywordControl,
      "最も長く一致する keyword.conditional")
    for name in ["number", "constant", "text.emphasis", "spell"] {
      XCTAssertNil(CaptureRoleMap.role(for: name), name)
    }
  }
}
