import AppKit
import OrbeTestSupport
import XCTest

@testable import Orbe

extension SourceControlPaneTests {
  /// 行の ＋ をポインタを動かさずに同じ位置で続けて押すと、押すたびに同じ区分の次の行（最後なら前の行）がポインタの下に
  /// 来て、次々にステージされる——上の「ステージ済み」の注記の行が行に替わって行が下がっても、短い列で送れなくても。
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

  /// 「ステージ済み」の唯一の行の − を同じ位置で続けて押すと、1 回目で解除され、ポインタの下には区分の注記の行が来て、
  /// 2 回目は何も起きない（続けて押すつもりの押下で、ほかの部品を押さない）。ポインタを枠の外へ動かせば、「変更」へ移った
  /// 行の ＋ を普通に押せる。押下はアプリの配送の口から送り、窓の段の守りも本物と同じく通す。
  func testPressingOnAfterTheLastStagedRowLandsOnTheNote() throws {
    let repo = try TempGitRepo()
    try repo.write("x1.txt", "x\n")
    try repo.write("x2.txt", "x\n")
    XCTAssertTrue(repo.git(["add", "x1.txt"]).isSuccess)
    let hosted = host(repo)
    placeOffscreen(hosted.window)
    let scm = hosted.scm
    pumpMain(until: { scm.changes.staged.count == 1 && scm.changes.changes.count == 1 }, "両方の区分")
    let staged = try row(hosted, .staged, "x1.txt")
    pumpMain(until: { self.slot(staged, in: hosted.pane) != nil }, timeout: 3, "載っている列に行")
    let slot = try XCTUnwrap(slot(staged, in: hosted.pane))
    let list = try XCTUnwrap(slot.superview as? RowListView<ScmListSource>)
    let minus = try XCTUnwrap(slot.buttonRects().first { $0.0.control == .unstage }?.1)
    let spot = slot.convert(NSPoint(x: minus.midX, y: minus.midY), to: nil)
    func press(at point: NSPoint) {
      NSApp.sendEvent(.mouse(.leftMouseDown, at: point, in: hosted.window))
    }

    press(at: spot)
    pumpMain(
      until: {
        scm.control.operations.isEmpty && scm.changes.staged.isEmpty
          && list.rowCount == scm.layout.items.count
      }, timeout: 20, "解除して列を読み直す")
    let under = list.convert(spot, from: nil)
    XCTAssertEqual(
      list.rect(ofRow: 1).contains(under) ? scm.layout.items[1] : nil, .note(.staged, .empty),
      "前提: ポインタの下は「ステージ済み」の注記の行")
    press(at: spot)
    XCTAssertTrue(scm.control.operations.isEmpty, "注記の行の上の押下は何もしない")

    let came = try XCTUnwrap(self.slot(try row(hosted, .changes, "x1.txt"), in: hosted.pane))
    let plus = try XCTUnwrap(came.buttonRects().first { $0.0.control == .stage }?.1)
    let target = came.convert(NSPoint(x: plus.midX, y: plus.midY), to: nil)
    NSApp.sendEvent(.mouse(.mouseMoved, at: target, in: hosted.window))
    press(at: target)
    pumpMain(
      until: { scm.control.operations.isEmpty && scm.changes.staged.count == 1 }, timeout: 20,
      "枠の外へ動いた後は普通にステージできる")
  }
}
