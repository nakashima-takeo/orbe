import OrbeTerminalCore
import OrbeTestSupport
import XCTest

@testable import Orbe

final class ControlInputTests: OrbeTestCase {
  func testAKeyArrivesWithoutTheKeyBindingsAndOptionSettingOfTheUser() throws {
    try useUserConfig("keybind = ctrl+j=text:bound\nmacos-option-as-alt = false\n")
    let dump = try dump(.legacy)
    let terminal = try XCTUnwrap(dump.tab.terminalBody).terminal
    for (spec, bytes) in [
      ("ctrl+j", "\n"), ("alt+left", "\u{1b}[1;3D"), ("alt+b", "\u{1b}b"),
    ] {
      terminal.press(try XCTUnwrap(ControlKey.parse(spec)))

      XCTAssertEqual(dump.next(), TtyDumpTab.hex(bytes), spec)
    }
  }

  func testControlInputKeepsItsPlaceAmongTheKeysPressedOnTheScreen() throws {
    let dump = try dump(.paste)
    let view = try XCTUnwrap(dump.tab.surface)
    let terminal = try XCTUnwrap(dump.tab.terminalBody).terminal
    let inputs = try XCTUnwrap(view.surface).inputs
    let count = 20
    let expected = TtyDumpTab.hex(
      String(
        repeating: "a\u{1b}[200~b\u{1b}[201~\u{1b}[A\u{1b}[200~c\u{1b}[201~", count: count))

    for handling in [TerminalInputQueue.Handling.pass, .hold] {
      inputs.handling = handling
      for _ in 1...count {
        PhysicalKey.a.type(into: view)
        terminal.paste("b")
        terminal.press(TerminalKeyPress(.named(.up)))
        view.surface?.paste("c")
      }
      inputs.handling = .pass

      XCTAssertEqual(dump.next(bytes: expected.count / 2), expected, "\(handling)")
    }
  }
}
