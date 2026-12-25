import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceFlushTests: EngineTestCase {
  private func rows(_ count: Int) -> String {
    (0..<count).map { "row \($0)" }.joined(separator: "\n") + "\n"
  }

  func testCallsFromOrbeInOneTurnAreFlushedOnceAtItsEnd() throws {
    let opened = try open(rows(500), size: CGSize(width: 400, height: 184))
    let surface = opened.surface
    let before = surface.drawn.revision
    let target = opened.document.text.lineStart(300)
    surface.selectedRange = NSRange(location: target, length: 3)
    surface.reveal(NSRange(location: target, length: 0), policy: .center)
    XCTAssertEqual(surface.material.revision, before, "並びの途中では箱へ書かない")
    XCTAssertEqual(surface.selectedRange, NSRange(location: target, length: 3))
    let first = opened.surface.viewportLines.first
    XCTAssertEqual(
      first + opened.surface.viewportLines.visible / 2, 300.5, accuracy: 1, "読み取りは今の値")
    pumpMainOnce()
    XCTAssertEqual(surface.material.revision, before + 1, "周の終わりに 1 回だけ書く")
    let material = surface.material.read()
    XCTAssertEqual(material.caret.selections, [NSRange(location: target, length: 3)])
    XCTAssertEqual(
      surface.placed.scroll.frame(at: 0, material: material.revision).position.y,
      Double(first) * Double(surface.config.lineHeight), accuracy: 1e-6, "同じ書き込みで位置も出る")
  }

  func testTheLinkPointerIsWrittenWithTheTurnAndClearedWhenTheFocusLeaves() throws {
    let opened = try open(rows(20))
    let surface = opened.surface
    surface.updateFocus(true)
    pumpMainOnce()
    let before = surface.material.revision
    surface.setLinkPointer(CGPoint(x: 40, y: 10))
    XCTAssertEqual(surface.material.revision, before, "並びの途中では箱へ書かない")
    pumpMainOnce()
    XCTAssertEqual(surface.material.revision, before + 1, "周の終わりに 1 回だけ書く")
    XCTAssertNotNil(surface.material.read().linkPointer)
    surface.updateFocus(false)
    surface.flush()
    XCTAssertNil(surface.material.read().linkPointer, "焦点を失えば下線は消える")
  }

  func testAChangeMadeWhileFlushingAtTheEndOfATurnWakesTheNextTurn() throws {
    let stacked = try makeStack(a: rows(200), b: rows(120), height: 300)
    let (stack, a) = (stacked.stack, stacked.a)
    let c = try open(rows(20))
    pumpMainOnce()
    let scheduler = FlushScheduler.shared
    var woken = 0
    let wake = scheduler.wakeMain
    scheduler.wakeMain = { woken += 1 }
    defer { scheduler.wakeMain = wake }
    a.document.onViewportChange = { c.surface.setLinkPointer(CGPoint(x: 40, y: 10)) }
    stack.scroll(toSection: "b")
    XCTAssertTrue(c.surface.pending.isEmpty, "前提: 出す前は c に変化が無い")
    pumpMainOnce()
    XCTAssertFalse(c.surface.pending.isEmpty, "前提: 出す中で c に変化が積まれた")
    XCTAssertEqual(woken, 1, "すぐ次の周を起こす")
    pumpMainOnce()
    XCTAssertTrue(c.surface.pending.isEmpty, "次の周で出る")
    XCTAssertEqual(woken, 1, "残りが無ければ起こさない")
  }

  func testOrbesReactionToAnInputIsFlushedWithIt() throws {
    let opened = try open("abc\n")
    _ = host(opened)
    let surface = opened.surface
    opened.document.onSelectionChange = {
      surface.setIndentation(Indentation(unit: 2, usesTabs: false))
    }
    let before = surface.drawn.revision
    try key(opened, "x")
    XCTAssertEqual(surface.material.revision, before + 1, "打鍵の処理の終わりに 1 回")
    XCTAssertEqual(surface.material.read().tabColumns, 2, "反応も同じ書き込み")
    XCTAssertEqual(surface.material.read().caret.carets, [1])
  }

  func testEachInputOfTheSurfaceIsFlushedAtTheEndOfItsHandling() throws {
    let opened = try open("abc def\nghi\n")
    _ = host(opened)
    let surface = opened.surface
    let view = surface.placed.view
    let board = privatePasteboard(opened)
    fakeInputMethod(opened)
    surface.flush()
    func flushed(_ label: String, _ input: () throws -> Void) rethrows {
      try input()
      XCTAssertTrue(surface.pending.isEmpty, label)
    }
    try flushed("押す") { try mouse(opened, .leftMouseDown, at: point(opened, row: 0, column: 1)) }
    try flushed("ドラッグ") {
      try mouse(opened, .leftMouseDragged, at: point(opened, row: 0, column: 5))
    }
    try flushed("離す") { try mouse(opened, .leftMouseUp, at: point(opened, row: 0, column: 5)) }
    flushed("カット") { view.cut(nil) }
    board.clearContents()
    board.setString("zz", forType: .string)
    flushed("サービスの返し") { _ = view.readSelection(from: board) }
    flushed("変換") { replay([.mark("か")], on: opened) }
    flushed("変換中の undo") { view.undo(nil) }
    flushed("undo") { view.undo(nil) }
    flushed("redo") { view.redo(nil) }
    let drag = FakeDraggingInfo(
      at: view.convert(point(opened, row: 1, column: 1), to: nil), pasteboard: board,
      operations: .copy)
    flushed("落とすドラッグ") { _ = view.draggingUpdated(drag) }
    flushed("外れる") { view.draggingExited(drag) }
  }

  func testAPlacedPositionIsFlushedBeforeAFingerEvent() throws {
    let opened = try open(rows(500), size: CGSize(width: 400, height: 184))
    let surface = opened.surface
    surface.flush()
    let lineHeight = Double(surface.config.lineHeight)
    surface.scroll(toFirstLine: 100)
    surface.placed.scroll(
      ScrollInput(timestamp: CACurrentMediaTime(), delta: SIMD2(0, -30), precise: true))
    XCTAssertEqual(
      surface.placed.scroll.peek(at: CACurrentMediaTime()).position.y, 100 * lineHeight + 30)
    XCTAssertTrue(surface.pending.isEmpty, "指の出来事の処理の終わりに出している")
  }

  func testATransactionShowingAVisibleCaretKeepsTheOverscrolledPosition() throws {
    let opened = try open(rows(50), size: CGSize(width: 400, height: 184))
    let surface = opened.surface
    surface.flush()
    let lineHeight = Double(surface.config.lineHeight)
    let pull = try XCTUnwrap(
      (1...2000).map { Double($0) * 0.37 }.first {
        let shown = -$0 / ScrollPhysics.stiffness
        return shown / lineHeight * lineHeight != shown
      }, "前提: 往復で 1ulp ずれる位置がある")
    let now = CACurrentMediaTime()
    surface.placed.scroll(ScrollInput(timestamp: now, delta: .zero, precise: true, phase: .began))
    surface.placed.scroll(
      ScrollInput(timestamp: now + 0.01, delta: SIMD2(0, pull), precise: true, phase: .changed))
    let pulled = surface.placed.scroll.peek(at: now + 0.01).position.y
    XCTAssertLessThan(pulled, 0, "前提: 先頭より上へ引っ張っている")
    surface.editor.perform(.insert("x"))
    surface.flush()
    XCTAssertEqual(opened.document.text.length, rows(50).utf16.count + 1, "前提: 打った")
    XCTAssertEqual(surface.placed.scroll.peek(at: now + 0.01).position.y, pulled, "引っ張っている位置のまま")
  }
}
