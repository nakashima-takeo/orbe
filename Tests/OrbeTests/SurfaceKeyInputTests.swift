import AppKit
import XCTest

@testable import Orbe

final class SurfaceKeyInputTests: OrbeTestCase {
  override func setUpWithError() throws {
    try super.setUpWithError()
    try stageCuratedDefaults()
  }

  private func repoRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }

  private func assertSendKey(
    _ spec: String, arrives bytes: String, in dump: TtyDumpTab,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    dump.tab.terminalBody!.terminal.press(
      try XCTUnwrap(ControlKey.parse(spec), "\(spec) が解決できない", file: file, line: line))
    XCTAssertEqual(
      dump.next(file: file, line: line), TtyDumpTab.hex(bytes),
      "send_key \(spec) の受信バイトが違う", file: file, line: line)
  }

  func testCuratedDefaultsEncodeOptionAsAlt() throws {
    let defaults = try String(
      contentsOf: repoRoot().appendingPathComponent("app/orbe-defaults.conf"), encoding: .utf8)
    XCTAssertTrue(
      defaults.split(separator: "\n").contains("macos-option-as-alt = true"),
      "app/orbe-defaults.conf に macos-option-as-alt = true が無い（US / USInternational 以外で alt+<文字> が素の文字になる）"
    )
  }

  func testLegacyEncodesNamedKeys() throws {
    let dump = try dump(.legacy)
    try assertSendKey("enter", arrives: "\r", in: dump)
    try assertSendKey("up", arrives: "\u{1b}[A", in: dump)
    try assertSendKey("ctrl+up", arrives: "\u{1b}[1;5A", in: dump)
    try assertSendKey("shift+tab", arrives: "\u{1b}[Z", in: dump)
    try assertSendKey("escape", arrives: "\u{1b}", in: dump)
    try assertSendKey("alt+enter", arrives: "\u{1b}\r", in: dump)
  }

  func testBracketedPasteDoesNotWrapKeys() throws {
    let dump = try dump(.paste)
    try assertSendKey("ctrl+c", arrives: "\u{03}", in: dump)
    try assertSendKey("alt+b", arrives: "\u{1b}b", in: dump)
    try assertSendKey("space", arrives: " ", in: dump)
    try assertSendKey("enter", arrives: "\r", in: dump)
  }

  func testKittyProtocolEncodesModifiedKeysAsCSIu() throws {
    let dump = try dump(.kitty)
    try assertSendKey("ctrl+c", arrives: "\u{1b}[99;5u", in: dump)
    try assertSendKey("alt+b", arrives: "\u{1b}[98;3u", in: dump)
    try assertSendKey("ctrl+enter", arrives: "\u{1b}[13;5u", in: dump)
    try assertSendKey("shift+a", arrives: "A", in: dump)
    try assertSendKey("shift+1", arrives: "\u{1b}[49;2u", in: dump)
  }
}
