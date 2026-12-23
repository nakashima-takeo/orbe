import AppKit
import XCTest

@testable import Orbe

/// 右クリックのメニューの入口——⌃クリックは行のクリックにならず、⌃↩ と読み上げからのメニューは、見えている選択の行に出る。
///
/// 壊れると何が起きるか。⌃クリックでメニューを出すと、行のファイルが開くか、打っていた欄から焦点が抜ける。⌃↩ のメニューが、
/// 選んでいない行に出る。
extension RowListTests {
  func testAControlClickIsNotAClick() {
    let hosted = host(rowCount: 3)
    placeOffscreen(hosted.window)
    // 並べた窓は、最初の焦点を列へ入れる。
    hosted.window.makeFirstResponder(nil)
    let point = hosted.list.convert(NSPoint(x: 40, y: 1.5 * rowHeight), to: nil)

    deliverClick(at: point, in: hosted.window, modifierFlags: .control)
    XCTAssertEqual(hosted.source.clicks, [])
    XCTAssertFalse(hosted.window.firstResponder === hosted.list, "焦点も取らない")

    deliverClick(at: point, in: hosted.window)
    XCTAssertEqual(hosted.source.clicks, ["click 1"], "同じ点のふつうのクリック")
    XCTAssertTrue(hosted.window.firstResponder === hosted.list)
  }

  /// 選択が無いか見えていなければ、メニューを出す場所を持たない。
  func testTheKeyboardMenuIsAnchoredToTheVisiblePartOfTheSelection() {
    let hosted = host()
    let list = hosted.list
    XCTAssertEqual(list.selectionAnchorRect, .null, "選択が無い")

    hosted.rows.update(rowsVersion: 0, selection: 2, emoji: nil, wantsFocus: false)
    XCTAssertEqual(list.selectionAnchorRect, NSRect(x: 0, y: 40, width: 200, height: 20))
    scroll(hosted, by: 50)
    XCTAssertEqual(
      list.selectionAnchorRect, NSRect(x: 0, y: 50, width: 200, height: 10), "半分だけ見えている")
    scroll(hosted, by: 20)
    XCTAssertEqual(list.selectionAnchorRect, .null, "見えていない")
  }
}
