import OrbeTerminalCore
import XCTest

@testable import OrbeTerminalHost

final class PassiveInputFilterTests: OrbeTestCase {
  func testOnlyAnInputMadeOfScrollsAndMouseReportsPasses() {
    let passing =
      [
        "\u{1B}[M !!", "\u{1B}[<0;-1;24M\u{1B}[<0;1;1m", "\u{1B}[32;1;1M",
      ].map { Array($0.utf8) } + [[0x1B, 0x5B, 0x4D, 0x20, 0xFF, 0x80]]
    for input in passing { XCTAssertEqual(filter().passing(input), input, "\(input)") }

    let dropped = [
      "a", "\r", "\u{3}", "\u{1B}", "\u{1B}[", "\u{1B}[C", "\u{1B}OC", "\u{1B}[I", "\u{1B}[?997;1n",
      "\u{C}", "\u{1B}[A\r", "\u{1B}[M !", "\u{1B}[M \u{1F}!", "\u{1B}[<0;1;1", "\u{1B}[<-1;1;1M",
      "\u{1B}[<0;1M", "\u{1B}[<0;;1M", "\u{1B}[<0;1234567890;1M", "\u{1B}[32;-1;1M",
      "\u{1B}[32;1;1m",
    ].map { Array($0.utf8) }
    for input in dropped { XCTAssertNil(filter().passing(input), "\(input)") }
  }

  func testAnArrowPassesOnlyWhileScrollingWritesArrows() {
    for input in ["\u{1B}[A", "\u{1B}[B", "\u{1B}OA\u{1B}OB"].map({ Array($0.utf8) }) {
      XCTAssertEqual(filter(scrollsWithArrows: true).passing(input), input, "\(input)")
      XCTAssertNil(filter().passing(input), "\(input)")
    }
  }

  func testAMouseReportInUTF8TakesExactlyThreeCharacters() {
    let filter = filter(usesUTF8Mouse: true)
    let longest: [UInt8] = [0x1B, 0x5B, 0x4D, 0x20, 0xDF, 0xBF, 0xC2, 0x80]
    XCTAssertEqual(filter.passing(longest), longest)
    for characters: [UInt8] in [
      [0x20, 0xFF, 0x80], [0x20, 0xC1, 0xBF, 0x20], [0x20, 0xE0, 0xA0, 0x80, 0x20],
      [0x20, 0x20, 0xC2], [0x20, 0x20, 0xC2, 0x20],
    ] {
      XCTAssertNil(filter.passing([0x1B, 0x5B, 0x4D] + characters), "\(characters)")
    }
  }

  func testAMouseReportInPixelsIsConvertedToTheCellsOfTheTerminal() {
    let report = "\u{1B}[<0;19;-1M"
    func passed(_ cell: TerminalSize?, _ terminalCell: TerminalSize) -> String? {
      PassiveInputFilter(
        cell: cell.map(CellSize.init), terminalCell: CellSize(terminalCell), usesUTF8Mouse: false,
        usesPixelMouse: true, scrollsWithArrows: false
      ).passing(Array(report.utf8)).flatMap { String(bytes: $0, encoding: .utf8) }
    }
    XCTAssertEqual(passed(size(20, 40), size(10, 20)), "\u{1B}[<0;9;-1M", "同じセルに収まる")
    XCTAssertEqual(passed(size(10, 20), size(20, 40)), "\u{1B}[<0;38;-2M")
    for (cell, terminalCell) in [
      (nil, size(10, 20)), (size(0, 20), size(10, 20)), (size(10, .max), size(10, 20)),
      (size(10, 20), size(10, 0)),
    ] {
      XCTAssertNil(passed(cell, terminalCell), "\(String(describing: cell)) \(terminalCell)")
    }
  }

  private func filter(
    usesUTF8Mouse: Bool = false, scrollsWithArrows: Bool = false
  ) -> PassiveInputFilter {
    PassiveInputFilter(
      cell: nil, terminalCell: CellSize(size(10, 20)), usesUTF8Mouse: usesUTF8Mouse,
      usesPixelMouse: false, scrollsWithArrows: scrollsWithArrows)
  }

  private func size(_ cellWidth: UInt32, _ cellHeight: UInt32) -> TerminalSize {
    TerminalSize(columns: 80, rows: 24, cellWidth: cellWidth, cellHeight: cellHeight)
  }
}
