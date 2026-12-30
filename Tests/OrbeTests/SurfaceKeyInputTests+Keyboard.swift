import AppKit
import Carbon.HIToolbox
import XCTest

@testable import Orbe

extension SurfaceKeyInputTests {
  private func assertTyped(
    _ key: PhysicalKey, arrives bytes: String, in dump: TtyDumpTab,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    key.type(into: dump.tab.surface!)
    XCTAssertEqual(
      dump.next(file: file, line: line), TtyDumpTab.hex(bytes),
      "物理キー \(key.unmodified)（characters \(TtyDumpTab.hex(key.characters))）の受信バイトが違う",
      file: file, line: line)
  }

  func testPhysicalKeysArriveInTheFormOfTheProgram() throws {
    let dump = try dump(.legacy)
    assertTyped(.a, arrives: "a", in: dump)
    assertTyped(.shiftA, arrives: "A", in: dump)
    assertTyped(.ctrlC, arrives: "\u{03}", in: dump)
    assertTyped(.enter, arrives: "\r", in: dump)
    assertTyped(.optionB, arrives: "\u{1b}b", in: dump)
  }

  func testPhysicalModifiedBackspaceKeepsModifiersUnderKittyProtocol() throws {
    let dump = try dump(.kitty)
    assertTyped(.shiftBackspace, arrives: "\u{1b}[127;2u", in: dump)
    assertTyped(.optionBackspace, arrives: "\u{1b}[127;3u", in: dump)
  }

  func testCommandSIsNotSwallowedByChromeAndReachesTheTerminal() throws {
    let dump = try dump(.kitty)
    assertTyped(.commandS, arrives: "\u{1b}[115;9u", in: dump)
  }
}
