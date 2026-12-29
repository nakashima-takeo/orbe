import GhosttyKit
import XCTest

@testable import Orbe

final class ControlKeyParseTests: OrbeTestCase {
  private func mods(_ raw: UInt32) -> ghostty_input_mods_e { ghostty_input_mods_e(rawValue: raw) }

  private func char(
    _ text: String, unshifted: UInt32, mods rawMods: UInt32 = 0, consumed rawConsumed: UInt32 = 0
  ) -> SurfaceKeyInput {
    SurfaceKeyInput(
      keycode: SurfaceKeyInput.noKeycode, text: text, unshiftedCodepoint: unshifted,
      mods: mods(rawMods), consumedMods: mods(rawConsumed))
  }

  func testPlainSingleChar() {
    XCTAssertEqual(ControlKey.parse("a"), char("a", unshifted: 0x61))
    XCTAssertEqual(ControlKey.parse("A"), char("a", unshifted: 0x61))
  }

  func testAltAliasesParseAsAlt() throws {
    let alt = try XCTUnwrap(ControlKey.parse("alt+b"))
    for spec in ["option+b", "opt+b", "meta+b"] {
      XCTAssertEqual(ControlKey.parse(spec), alt, spec)
    }
  }

  func testSpecsWithoutATerminalFormAreRejected() {
    for spec in [
      "cmd+c", "super+a", "hyper+a", "", "ctrl+", "abc", "👨‍👩‍👧", "\u{03}", "\u{7f}",
    ] {
      XCTAssertNil(ControlKey.parse(spec), spec.debugDescription)
    }
  }

  func testNonAsciiSingleScalar() {
    XCTAssertEqual(ControlKey.parse("あ"), char("あ", unshifted: 0x3042))
    XCTAssertEqual(
      ControlKey.parse("shift+é"),
      char(
        "É", unshifted: 0xE9, mods: GHOSTTY_MODS_SHIFT.rawValue,
        consumed: GHOSTTY_MODS_SHIFT.rawValue))
  }
}
