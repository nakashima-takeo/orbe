import OrbeTerminalCore
import XCTest

@testable import Orbe

final class ControlKeyParseTests: OrbeTestCase {
  func testKeysAreReadWithTheirModifiers() {
    let expected: [String: TerminalKeyPress] = [
      "a": .init(.character("a")), "A": .init(.character("a")), "あ": .init(.character("あ")),
      "shift+é": .init(.character("é"), modifiers: .shift),
      "ctrl+shift+PageUp": .init(.named(.pageUp), modifiers: [.control, .shift]),
      "cmd+left": .init(.named(.left), modifiers: .command),
    ]
    for (spec, key) in expected { XCTAssertEqual(ControlKey.parse(spec), key, spec) }
    for spec in ["alt+b", "option+b", "opt+b", "meta+b"] {
      XCTAssertEqual(ControlKey.parse(spec), .init(.character("b"), modifiers: .alt), spec)
    }
  }

  func testSpecsWithoutATerminalFormAreRejected() {
    for spec in [
      "cmd+c", "super+a", "hyper+a", "", "ctrl+", "abc", "👨‍👩‍👧", "\u{03}", "\u{7f}",
    ] {
      XCTAssertNil(ControlKey.parse(spec), spec.debugDescription)
    }
  }
}
