import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SourceControlPaneTests {
  func testPressingTheSameSpotStagesTheFollowingRowsOneAfterAnother() throws {
    let repo = try TempGitRepo()
    for name in ["x1.txt", "x2.txt", "x3.txt", "x4.txt"] { try repo.write(name, "x\n") }
    let hosted = host(repo)
    let scm = hosted.scm
    pumpMain(until: { scm.changes.changes.count == 4 }, "変更の行")
    let first = try row(hosted, .changes, "x2.txt")
    pumpMain(until: { self.slot(first, in: hosted.pane) != nil }, timeout: 3, "載っている列に行")
    let slot = try XCTUnwrap(slot(first, in: hosted.pane))
    let list = try XCTUnwrap(slot.superview as? RowListView<ScmListSource>)
    let plus = try XCTUnwrap(slot.buttonRects().first { $0.0.control == .stage }?.1)
    let spot = slot.convert(NSPoint(x: plus.midX, y: plus.midY), to: nil)

    var staged: [String] = []
    for expected in ["x2.txt", "x3.txt", "x4.txt", "x1.txt"] {
      list.mouseDown(
        with: NSEvent.mouseEvent(
          with: .leftMouseDown, location: spot, modifierFlags: [], timestamp: 0,
          windowNumber: hosted.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
          pressure: 1)!)
      staged.append(expected)
      pumpMain(
        until: {
          scm.control.operations.isEmpty && scm.changes.staged.count == staged.count
            && list.rowCount == scm.layout.items.count
        }, timeout: 20, "\(expected) を押した後のステージと列の読み直し")
      XCTAssertEqual(Set(scm.changes.staged.map(\.path)), Set(staged), "押した位置の行がステージされる")
    }
  }

  func testPressingOnAfterUnstagingLastOfTwoStagedRowsBlocksSlidingDiscardAll() throws {
    let repo = try TempGitRepo()
    try repo.write("a.txt", "edited\n")
    try repo.write("s1.txt", "1\n")
    try repo.write("s2.txt", "2\n")
    XCTAssertTrue(repo.git(["add", "s1.txt", "s2.txt"]).isSuccess)
    let hosted = host(repo)
    placeOffscreen(hosted.window)
    let scm = hosted.scm
    pumpMain(until: { scm.changes.staged.count == 2 && scm.changes.changes.count == 1 }, "両方の区分")
    let lastStaged = try row(hosted, .staged, "s2.txt")
    pumpMain(until: { self.slot(lastStaged, in: hosted.pane) != nil }, timeout: 3, "載っている列に行")
    let slot = try XCTUnwrap(slot(lastStaged, in: hosted.pane))
    let list = try XCTUnwrap(slot.superview as? RowListView<ScmListSource>)
    let minus = try XCTUnwrap(slot.buttonRects().first { $0.0.control == .unstage }?.1)
    let spot = slot.convert(NSPoint(x: minus.midX, y: minus.midY), to: nil)
    func press(at point: NSPoint) {
      NSApp.sendEvent(.mouse(.leftMouseDown, at: point, in: hosted.window))
    }

    press(at: spot)
    pumpMain(
      until: {
        scm.control.operations.isEmpty && scm.changes.staged.count == 1
          && scm.changes.changes.count == 2 && list.rowCount == scm.layout.items.count
      }, timeout: 20, "末尾行を解除して列を読み直す")

    let changesRow = try XCTUnwrap(scm.layout.index[.section(.changes)])
    let changesSlot = try XCTUnwrap(self.slot(changesRow, in: hosted.pane))
    let discardAll = try XCTUnwrap(
      changesSlot.buttonRects().first { $0.0.control == .discardAll }?.1)
    let under = changesSlot.convert(spot, from: nil)
    XCTAssertTrue(
      discardAll.contains(under), "前提: 元の − の中心直下に「変更」見出しの .discardAll が滑り込む")

    press(at: spot)
    XCTAssertFalse(hosted.pane.confirm.isShown, "押し続けの守りが .discardAll の誤発火を止める")
    XCTAssertTrue(scm.control.operations.isEmpty, "誤破棄の操作は始まらない")

    let outside = NSPoint(x: spot.x - 80, y: spot.y)
    NSApp.sendEvent(.mouse(.mouseMoved, at: outside, in: hosted.window))
    NSApp.sendEvent(.mouse(.mouseMoved, at: spot, in: hosted.window))
    press(at: spot)
    XCTAssertTrue(hosted.pane.confirm.isShown, "枠外へ動かした後の押下では .discardAll が効く")
  }
}
