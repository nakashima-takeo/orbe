import OrbeTerminalCore
import OrbeTerminalWire
import XCTest

@testable import Orbe

final class ScreenSharingTests: OrbeTestCase {
  private static let size = TerminalSize(columns: 80, rows: 24, cellWidth: 10, cellHeight: 20)
  private static let automaticInputs = [
    "\u{1b}[I", "\u{1b}[O", "\u{1b}[?997;1n", "\u{1b}[?999;1n",
    "\u{1b}]5522;type=read:status=EPERM\u{1b}\\",
  ]

  private func grid(
    isInControl: Bool = false, controller: String? = "別の画面"
  ) -> TerminalGrid {
    TerminalGrid(columns: 80, rows: 24, isInControl: isInControl, controller: controller)
  }

  private static func fitted(cellWidth: UInt32) -> TerminalSize {
    TerminalSize(columns: 80, rows: 24, cellWidth: cellWidth, cellHeight: 12)
  }

  private func viewOnly() -> ScreenSharing {
    var sharing = ScreenSharing()
    XCTAssertTrue(sharing.receive(grid(), isAdditional: true, size: Self.size))
    return sharing
  }

  private func takes(_ sharing: ScreenSharing, _ input: String) -> Bool {
    sharing.isTyped(Array(input.utf8))
  }

  func testAutomaticReportsDoNotTakeControlInsideOrOutsideAKeystroke() {
    var sharing = viewOnly()
    for isInKeystroke in [false, true, false] {
      sharing.isInKeystroke = isInKeystroke
      for input in Self.automaticInputs {
        XCTAssertFalse(takes(sharing, input), "\(isInKeystroke) \(input.debugDescription)")
      }
    }
    sharing.isInKeystroke = true
    XCTAssertTrue(takes(sharing, "a"), "報告の後の打鍵で引き継がない")
  }

  func testOnlyInputWrittenByAKeystrokeTakesControl() {
    var sharing = viewOnly()
    XCTAssertFalse(takes(sharing, "\u{1b}[<0;1;1M"))
    sharing.isInKeystroke = true
    XCTAssertTrue(takes(sharing, "\u{1b}[A"))
  }

  func testTheMainScreenDoesNotTakeVacantControlByFittingItself() {
    var sharing = ScreenSharing()
    _ = sharing.receive(grid(), isAdditional: false, size: Self.size)
    let (fitted, refitted) = (Self.fitted(cellWidth: 6), Self.fitted(cellWidth: 5))
    XCTAssertEqual(sharing.nextStep(at: fitted), .resize)

    _ = sharing.receive(grid(controller: nil), isAdditional: false, size: fitted)

    XCTAssertTrue(sharing.isControlVacant)
    XCTAssertNil(sharing.nextStep(at: refitted))
  }

  func testAScreenThatNeverReceivesAGridRequestsNothing() {
    var sharing = ScreenSharing()
    sharing.resized(to: Self.size)

    XCTAssertFalse(sharing.screenEnded(isIntact: false))
    XCTAssertNil(sharing.nextStep(at: Self.size))
  }
}
