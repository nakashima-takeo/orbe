import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
  private func tab(body: CGFloat) -> (WorkspaceTab, NSWindow) {
    tab(width: body + Theme.Layout.editorSidebar + Theme.Stroke.hairline)
  }

  private func resize(_ window: NSWindow, body: CGFloat) {
    resize(window, width: body + Theme.Layout.editorSidebar + Theme.Stroke.hairline)
  }

  private func openSideDiff(_ tab: WorkspaceTab, _ path: String) throws -> EditorDiff {
    let diff = try tab.group.editor.openDiff(id(path, .workingTree))
    pumpMain(until: { diff.presented == .side && diff.shownSurfaces.count == 2 }, "並列")
    return diff
  }

  private func sideWidths(_ diff: EditorDiff) throws -> [CGFloat] {
    try diff.shownSurfaces.map { try engine($0).size.width }
  }

  private func bodyPoint(_ pane: EditorPaneView, _ x: CGFloat) -> NSPoint {
    let body = pane.bodyRect
    return pane.convert(
      NSPoint(x: body.minX + x, y: body.minY + Theme.Layout.editorDiffHeader + 40), to: nil)
  }

  private func send(
    _ pane: EditorPaneView, _ type: NSEvent.EventType, at x: CGFloat, clickCount: Int = 1
  ) throws {
    let window = try XCTUnwrap(pane.window)
    let view = try XCTUnwrap(pane.diffList).stack.view
    let event = NSEvent.mouse(type, at: bodyPoint(pane, x), in: window, clickCount: clickCount)
    switch type {
    case .leftMouseDown: view.mouseDown(with: event)
    case .leftMouseDragged: view.mouseDragged(with: event)
    default: view.mouseUp(with: event)
    }
  }

  private func drag(_ pane: EditorPaneView, from: CGFloat, to: CGFloat) throws {
    try send(pane, .leftMouseDown, at: from)
    try send(pane, .leftMouseDragged, at: to)
  }

  private func release(_ pane: EditorPaneView, at x: CGFloat) throws {
    try send(pane, .leftMouseUp, at: x)
  }

  func testDraggingTheDividerMovesItWithThePointerAndKeepsThePairsAligned() throws {
    let long = (0..<40).map { "word\($0)" }.joined(separator: " ")
    try repo.write("a.txt", [long, "one", long, "two"].joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "long"]).isSuccess)
    try repo.write("a.txt", [long, "ONE", long, "two"].joined(separator: "\n") + "\n")
    let gutter = Theme.Layout.editorDiffActionGutter
    let (tab, _) = tab(body: 1400 + gutter)
    let pane = tab.group.view.editor
    let diff = try openSideDiff(tab, "a.txt")
    XCTAssertEqual(try sideWidths(diff), [700, 700], "前提: 等分")
    XCTAssertEqual(pane.diffList?.layout.divider.width, gutter, "Changes 並列の境は 52pt ガター")
    XCTAssertEqual(pane.diffList?.layout.divider.style, .gutter)
    XCTAssertEqual(
      pane.diffList?.layout.divider.highlight,
      StackLayout.DividerHighlight(
        color: Theme.Color.editorDiffGutterResizeHighlight, width: Theme.Stroke.hairline),
      "中央ガターの境の強調は 1px アクセント線")

    try drag(pane, from: 700 + gutter / 2, to: 1000 + gutter / 2)
    XCTAssertEqual(try sideWidths(diff), [1000, 400], "当たりの中で掴めば、ドラッグした距離だけ境が動く")
    let (left, right) = (try engine(diff.oldSurface), try engine(diff.newSurface))
    XCTAssertLessThan(
      left.rows.segments(ofLine: 0), right.rows.segments(ofLine: 0),
      "前提: 同じ中身の行が、狭い右の方が多くの段に折り返される")
    for line in 0...3 {
      XCTAssertEqual(left.rows.unit(ofLine: line), right.rows.unit(ofLine: line), "行 \(line) の上端")
    }

    try drag(pane, from: 1000 + gutter / 2, to: 0)
    XCTAssertEqual(try sideWidths(diff), [280, 1120], "左は本体の 20% で止まる")
    try drag(pane, from: 280 + gutter / 2, to: 1400 + gutter)
    XCTAssertEqual(try sideWidths(diff), [1120, 280], "右は本体の 20% で止まる")
    try release(pane, at: 1400 + gutter)
  }

  func testDoubleClickingTheDividerReturnsToEvenWithoutGrabbing() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let gutter = Theme.Layout.editorDiffActionGutter
    let (tab, _) = tab(body: 1400 + gutter)
    let pane = tab.group.view.editor
    let diff = try openSideDiff(tab, "a.txt")
    try drag(pane, from: 700 + gutter / 2, to: 900 + gutter / 2)
    try release(pane, at: 900 + gutter / 2)
    XCTAssertEqual(try sideWidths(diff), [900, 500], "前提: 寄せてある")

    try send(pane, .leftMouseDown, at: 900 + gutter / 2)
    try send(pane, .leftMouseUp, at: 900 + gutter / 2)
    XCTAssertEqual(try sideWidths(diff), [900, 500], "1 回目の押下と離しでは動かない")
    try send(pane, .leftMouseDown, at: 900 + gutter / 2, clickCount: 2)
    XCTAssertEqual(try sideWidths(diff), [700, 700], "等分に戻る")
    try send(pane, .leftMouseDragged, at: 950 + gutter / 2)
    XCTAssertEqual(try sideWidths(diff), [700, 700], "2 回目の押下は掴みにならない")
    try send(pane, .leftMouseUp, at: 900 + gutter / 2)
  }

  func testTheRememberedRatioFollowsTheBodyWidth() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let gutter = Theme.Layout.editorDiffActionGutter
    let (tab, window) = tab(body: 1998 + gutter)
    let pane = tab.group.view.editor
    let diff = try openSideDiff(tab, "a.txt")
    try drag(pane, from: 999 + gutter / 2, to: 500 + gutter / 2)
    try release(pane, at: 500 + gutter / 2)
    XCTAssertEqual(try sideWidths(diff), [500, 1498], "前提: 比は 500 / 1998")

    resize(window, body: 1499 + gutter)
    XCTAssertEqual(try sideWidths(diff), [375, 1124], "本体の幅が変われば、同じ比で分け直す")
    resize(window, body: 999 + gutter)
    XCTAssertEqual(try sideWidths(diff), [250, 749])
    resize(window, body: 1998 + gutter)
    XCTAssertEqual(try sideWidths(diff), [500, 1498], "広げれば覚えた比に戻る")
  }

  func testTheSplitIsKeptAcrossDiffsOfTheGroupAndStartsEvenInAnotherGroup() throws {
    try repo.write("b.txt", "one\ntwo\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "b"]).isSuccess)
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("b.txt", "one\nTWO\n")
    let gutter = Theme.Layout.editorDiffActionGutter
    let (tab, _) = tab(body: 1400 + gutter)
    let pane = tab.group.view.editor
    _ = try openSideDiff(tab, "a.txt")
    try drag(pane, from: 700 + gutter / 2, to: 900 + gutter / 2)
    try release(pane, at: 900 + gutter / 2)

    let next = try openSideDiff(tab, "b.txt")
    XCTAssertEqual(try sideWidths(next), [900, 500], "同じ連の別の diff に残る")

    let (other, _) = self.tab(body: 1400 + gutter)
    let otherDiff = try openSideDiff(other, "a.txt")
    XCTAssertEqual(try sideWidths(otherDiff), [700, 700], "別の連は等分から")
  }

  func testTheDividerLeavesWithTheSideBySideDiff() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let gutter = Theme.Layout.editorDiffActionGutter
    let (tab, window) = tab(body: 1400 + gutter)
    let pane = tab.group.view.editor
    let diff = try openSideDiff(tab, "a.txt")

    resize(window, body: 999)
    pumpMain(until: { diff.presented == .inline && diff.shownSurfaces.count == 1 }, "インライン")
    try drag(pane, from: 700 + gutter / 2, to: 900 + gutter / 2)
    try release(pane, at: 900 + gutter / 2)
    XCTAssertEqual(pane.diffSplit, .even, "インラインの上のドラッグは比を変えない")
  }
}
