import OrbeTestSupport
import XCTest

@testable import Orbe

final class DragDropPathEscapeTests: OrbeTestCase {
  func testTheShellReadsAnyPathAsOneUnchangedArgument() throws {
    let names = [
      "My Documents", "a(b)[c]{d,e}", "a&b;c|d", "a'b\"c`echo d`", "a$HOME$(echo b)", "#a!b",
      "a<b>c*d?e", "a\\b", "a;\u{301}echo b", "a \u{301}b", "👨‍👩‍👧",
    ]
    let line = names.map(SurfaceView.escapeShellPath).joined(separator: " ")
    for shell in InteractiveShell.allCases {
      XCTAssertEqual(try shell.arguments(typed: line, home: TestScratch.caseDir), names, "\(shell)")
    }
  }

  func testControlCharactersAreRemoved() {
    XCTAssertEqual(
      SurfaceView.escapeShellPath("/tmp/a\nb\rc\r\nd\te\u{01}f\u{1B}g\u{7F}h"), "/tmp/abcdefgh")
  }
}
