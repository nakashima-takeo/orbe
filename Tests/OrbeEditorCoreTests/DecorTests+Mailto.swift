import XCTest

@testable import OrbeEditorCore

extension DecorTests {
  func testMailtoTrailingColonCombiningSuffixAndCloserDomain() {
    let schemes: LinkDetector.Schemes = [.web, .file, .mailto]
    let cases: [(String, [String])] = [
      ("mailto:a@example.org,b@example.org: 詳細", ["mailto:a@example.org,b@example.org"]),
      ("mailto:a@example.org,b@example.org:", ["mailto:a@example.org,b@example.org"]),
      ("mailto:a@example.org,b@example.org:! ", ["mailto:a@example.org,b@example.org"]),
      ("mailto:a@example.org,b@example.org:,foo", ["mailto:a@example.org,b@example.org"]),
      ("mailto:a@example.org,b@example.org:12", ["mailto:a@example.org"]),
      ("mailto:a@example.org,b@example.org:?subject=hello", ["mailto:a@example.org"]),
      ("mailto:a@example.org,a:@example.org", ["mailto:a@example.org"]),
      (
        "mailto:a@example.org,b@example.org#\u{20E3}",
        ["mailto:a@example.org,b@example.org#\u{20E3}"]
      ),
      (
        "mailto:a@example.org,b@example.org?\u{0300}id=123",
        ["mailto:a@example.org,b@example.org?\u{0300}id=123"]
      ),
      ("mailto:a@example.org,b@)", ["mailto:a@example.org"]),
      ("mailto:a@(x,b@)", ["mailto:a@(x"]),
    ]
    for (input, expected) in cases {
      XCTAssertEqual(urls(input, schemes: schemes), expected, input)
    }
  }
}
