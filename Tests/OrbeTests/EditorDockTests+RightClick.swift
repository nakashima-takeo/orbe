import AppKit
import XCTest

@testable import Orbe

extension EditorDockTests {
  func testARightClickOnThePopupDoesNotReachTheBodyBehindIt() throws {
    let hosted = try host()
    let pane = hosted.pane
    placeOffscreen(hosted.window)
    openAndSettle(hosted, Owner())
    let behind = try countRightClicks(behind: pane.dockHost)
    let ground = pane.convert(try XCTUnwrap(pane.dockHost.itemFrames.first), from: pane.dockHost)
    let press = { (x: CGFloat) in
      self.deliverRightClick(
        at: pane.convert(NSPoint(x: x, y: ground.midY), to: nil), in: hosted.window)
    }

    press(ground.minX + 4)
    XCTAssertEqual(behind.count, 0)
    XCTAssertTrue(hosted.popup.isOpen)

    press(ground.minX - 40)
    XCTAssertEqual(behind.count, 1, "ポップアップの外の右クリックは届く")
    XCTAssertFalse(hosted.popup.isOpen)
  }
}
