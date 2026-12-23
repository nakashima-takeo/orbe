import AppKit
import XCTest

@testable import Orbe

/// 開いているポップアップの上の右クリック。
///
/// 壊れると何が起きるか。コミットメッセージの欄のまわりを右クリックすると、ポップアップが閉じて本文のメニューが出る。
extension EditorDockTests {
  /// ポップアップの、メニューの出ない所の右クリックは、後ろの本文へ届かない。
  func testARightClickOnThePopupDoesNotReachTheBodyBehindIt() throws {
    let hosted = try host()
    let pane = hosted.pane
    placeOffscreen(hosted.window)
    openAndSettle(hosted, Owner())
    let behind = try countRightClicks(behind: pane.dockHost)
    let ground = pane.convert(try XCTUnwrap(pane.dockHost.itemFrames.first), from: pane.dockHost)
    let press = { (x: CGFloat) in
      try self.deliverRightClick(
        at: pane.convert(NSPoint(x: x, y: ground.midY), to: nil), in: hosted.window)
    }

    try press(ground.minX + 4)
    XCTAssertEqual(behind.count, 0)
    XCTAssertTrue(hosted.popup.isOpen)

    try press(ground.minX - 40)
    XCTAssertEqual(behind.count, 1, "ポップアップの外の右クリックは届く")
    XCTAssertFalse(hosted.popup.isOpen)
  }
}
