import OrbeTerminalCore
import OrbeTerminalWire
import XCTest

extension HostConnectionWireTests {
  func testACharacterKeyKeepsThePublishedFormAndAnUnknownKeyIsNotRead() {
    let press = ScreenMessage.key(TerminalKeyPress(.character("b"), modifiers: .alt))
    let published = Frame(
      kind: 19, payload: Array(#"{"character":"b","modifiers":["alt"]}"#.utf8))
    XCTAssertEqual(press.frames, [published])
    XCTAssertEqual(ScreenMessage(published), press)

    for unknown in [
      #"{"key":"later","modifiers":[]}"#, #"{"character":"ab","modifiers":[]}"#,
      #"{"key":"up","modifiers":["later"]}"#,
    ] {
      XCTAssertNil(ScreenMessage(Frame(kind: 19, payload: Array(unknown.utf8))), unknown)
    }
  }
}
