import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// 並列の diff の左右の幅——境の当たり（境の線に重ねた、押下とカーソルを受ける見えない細い領域）をドラッグすれば境がポインタに
/// 付いて動き、左右の面の幅が変わって対の行の上端は揃い続け、片側の最小幅で止まる。ダブルクリックで等分に戻る。覚えた比は、
/// 本体の幅が変わっても保たれ（狭まって最小幅で止めた表示では書き換えない）、同じ連（同じ worktree のタブの並び。
/// エディターを 1 つ共有する）の別の diff に残り、別の連は等分から始まる。本体が並列の diff でなくなれば、当たりは押下を
/// 受けず、ポインタが載っていたときの強調も消える。
///
/// 壊れると何が起きるか: 境を掴めない・ドラッグしても面が付いてこない・片側が潰れる。比を変えると左右の行がずれる。ダブルクリックで
/// 戻した直後に境がまた動く。窓を一度狭めただけで、広げても覚えた比に戻らない。ファイルを替えるたびに等分へ戻る。見えない
/// 当たりが文書やインラインの diff の上に残り、押下とカーソルを奪って、ドラッグすると比まで書き換わる。インラインを経て並列に
/// 戻ると、ポインタの無い境に強調の線が残る。
extension EditorDiffTests {
  /// 本体の幅が `body` になる窓で、根のタブを窓に載せる（左の列は既定の幅で開いている）。
  private func tab(body: CGFloat) -> (TerminalTab, NSWindow) {
    tab(width: body + Theme.Layout.editorSidebar + Theme.Stroke.hairline)
  }

  /// 本体の幅が `body` になるよう窓の幅を変える。
  private func resize(_ window: NSWindow, body: CGFloat) {
    resize(window, width: body + Theme.Layout.editorSidebar + Theme.Stroke.hairline)
  }

  /// `path` の作業ツリー diff を開き、並列の左右の面が出るまで待つ。
  private func openSideDiff(_ tab: TerminalTab, _ path: String) throws -> EditorDiff {
    let pane = tab.group.view.editor
    let diff = try tab.group.editor.openDiff(id(path, .workingTree))
    pumpMain(until: { diff.presented == .side && pane.diffSurfaces(diff).count == 2 }, "並列")
    return diff
  }

  /// 左右の面の幅。
  private func sideWidths(_ pane: EditorPaneView, _ diff: EditorDiff) -> [CGFloat] {
    pane.diffSurfaces(diff).map(\.view.frame.width)
  }

  /// 見出しの下の、本体の左端から `x` の点（エディター面 `pane` の座標）。
  private func bodyPoint(_ pane: EditorPaneView, _ x: CGFloat) -> NSPoint {
    NSPoint(x: pane.belowHeaderRect.minX + x, y: pane.belowHeaderRect.midY)
  }

  /// 境の当たりを、本体の左端から `from` の点で掴み、`to` までドラッグする（離さない）。
  private func drag(_ pane: EditorPaneView, from: CGFloat, to: CGFloat) throws {
    let window = try XCTUnwrap(pane.window)
    let handle = pane.diffDividerHandle
    handle.mouseDown(
      with: .mouse(.leftMouseDown, at: pane.convert(bodyPoint(pane, from), to: nil), in: window))
    handle.mouseDragged(
      with: .mouse(.leftMouseDragged, at: pane.convert(bodyPoint(pane, to), to: nil), in: window))
  }

  private func release(_ pane: EditorPaneView, at x: CGFloat) throws {
    let window = try XCTUnwrap(pane.window)
    pane.diffDividerHandle.mouseUp(
      with: .mouse(.leftMouseUp, at: pane.convert(bodyPoint(pane, x), to: nil), in: window))
  }

  /// 本体の左端から `x` の点の押下を受ける view。
  private func hit(_ pane: EditorPaneView, _ x: CGFloat) -> NSView? {
    pane.hitTest(pane.convert(bodyPoint(pane, x), to: pane.superview))
  }

  /// 境の線の上は当たりが受け、ドラッグすると境がポインタに付いて動いて左右の面の幅が変わる。同じ中身の長い行が左右で違う段数に
  /// 折り返されても、対の行の上端は揃う。左右とも最小幅で止まる。
  func testDraggingTheDividerMovesItWithThePointerAndKeepsThePairsAligned() throws {
    let long = (0..<40).map { "word\($0)" }.joined(separator: " ")
    try repo.write("a.txt", [long, "one", long, "two"].joined(separator: "\n") + "\n")
    XCTAssertTrue(repo.git(["commit", "-qam", "long"]).isSuccess)
    try repo.write("a.txt", [long, "ONE", long, "two"].joined(separator: "\n") + "\n")
    let (tab, _) = tab(body: 1401)
    let pane = tab.group.view.editor
    let diff = try openSideDiff(tab, "a.txt")
    XCTAssertEqual(sideWidths(pane, diff), [700, 700], "前提: 等分")
    XCTAssertTrue(hit(pane, 700.5) === pane.diffDividerHandle, "境の線の上は当たりが受ける")
    XCTAssertTrue(hit(pane, 699.5) === pane.diffDividerHandle, "左の面に重なる部分も当たりが受ける")
    XCTAssertTrue(hit(pane, 701.5) === pane.diffDividerHandle, "右の面に重なる部分も当たりが受ける")

    try drag(pane, from: 700.5, to: 1000.5)
    XCTAssertEqual(sideWidths(pane, diff), [1000, 400], "ドラッグした距離だけ境が動く")
    XCTAssertEqual(
      pane.diffSurfaces(diff)[1].view.frame.minX - pane.diffSurfaces(diff)[0].view.frame.maxX,
      Theme.Stroke.hairline, "境の線を挟む")
    XCTAssertTrue(hit(pane, 1000.5) === pane.diffDividerHandle, "当たりも境に付いてくる")
    let (left, right) = (try engine(diff.oldSurface), try engine(diff.newSurface))
    XCTAssertLessThan(
      left.rows.segments(ofLine: 0), right.rows.segments(ofLine: 0),
      "前提: 同じ中身の行が、狭い右の方が多くの段に折り返される")
    for line in 0...3 {
      XCTAssertEqual(left.rows.unit(ofLine: line), right.rows.unit(ofLine: line), "行 \(line) の上端")
    }

    try drag(pane, from: 1000.5, to: 0)
    XCTAssertEqual(sideWidths(pane, diff), [160, 1240], "左は最小幅で止まる")
    try drag(pane, from: 160.5, to: 1401)
    XCTAssertEqual(sideWidths(pane, diff), [1240, 160], "右は最小幅で止まる")
    try release(pane, at: 1401)
  }

  /// 境をダブルクリックすると等分に戻り、2 回目の押下のままドラッグしても境は動かない。
  func testDoubleClickingTheDividerReturnsToEvenWithoutGrabbing() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, window) = tab(body: 1401)
    let pane = tab.group.view.editor
    let diff = try openSideDiff(tab, "a.txt")
    try drag(pane, from: 700.5, to: 900.5)
    try release(pane, at: 900.5)
    XCTAssertEqual(sideWidths(pane, diff), [900, 500], "前提: 寄せてある")

    let handle = pane.diffDividerHandle
    let point = pane.convert(bodyPoint(pane, 900.5), to: nil)
    handle.mouseDown(with: .mouse(.leftMouseDown, at: point, in: window))
    handle.mouseUp(with: .mouse(.leftMouseUp, at: point, in: window))
    XCTAssertEqual(sideWidths(pane, diff), [900, 500], "1 回目の押下と離しでは動かない")
    handle.mouseDown(with: .mouse(.leftMouseDown, at: point, in: window, clickCount: 2))
    XCTAssertEqual(sideWidths(pane, diff), [700, 700], "等分に戻る")
    handle.mouseDragged(
      with: .mouse(
        .leftMouseDragged, at: pane.convert(bodyPoint(pane, 950.5), to: nil), in: window))
    XCTAssertEqual(sideWidths(pane, diff), [700, 700], "2 回目の押下は掴みにならない")
    handle.mouseUp(with: .mouse(.leftMouseUp, at: point, in: window))
  }

  /// 覚えた比は本体の幅に合わせて分け直す。本体が狭まって最小幅で止めた表示と、そこからさらに外へのドラッグは、覚えた比を
  /// 書き換えない——本体を広げれば覚えた比に戻る。
  func testTheRememberedRatioSurvivesABodyNarrowedToTheMinimum() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, window) = tab(body: 1999)
    let pane = tab.group.view.editor
    let diff = try openSideDiff(tab, "a.txt")
    try drag(pane, from: 999.5, to: 300.5)
    try release(pane, at: 300.5)
    XCTAssertEqual(sideWidths(pane, diff), [300, 1698], "前提: 比は 300 / 1998")

    resize(window, body: 1500)
    XCTAssertEqual(sideWidths(pane, diff), [225, 1274], "本体の幅が変われば、同じ比で分け直す")
    resize(window, body: 1000)
    XCTAssertEqual(sideWidths(pane, diff), [160, 839], "比のままでは最小幅を割るので、最小幅で止める")
    try drag(pane, from: 160.5, to: 110.5)
    try release(pane, at: 110.5)
    XCTAssertEqual(sideWidths(pane, diff), [160, 839], "最小幅より外へは動かない")

    resize(window, body: 1999)
    XCTAssertEqual(sideWidths(pane, diff), [300, 1698], "広げれば覚えた比に戻る")
  }

  /// 分け方は連ごとに 1 つ——同じ連で別のファイルの diff を開いても残り、別の連の diff は等分から始まる。
  func testTheSplitIsKeptAcrossDiffsOfTheGroupAndStartsEvenInAnotherGroup() throws {
    try repo.write("b.txt", "one\ntwo\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "b"]).isSuccess)
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    try repo.write("b.txt", "one\nTWO\n")
    let (tab, _) = tab(body: 1401)
    let pane = tab.group.view.editor
    _ = try openSideDiff(tab, "a.txt")
    try drag(pane, from: 700.5, to: 900.5)
    try release(pane, at: 900.5)

    let next = try openSideDiff(tab, "b.txt")
    XCTAssertEqual(sideWidths(pane, next), [900, 500], "同じ連の別の diff に残る")

    let (other, _) = self.tab(body: 1401)
    let otherDiff = try openSideDiff(other, "a.txt")
    XCTAssertEqual(sideWidths(other.group.view.editor, otherDiff), [700, 700], "別の連は等分から")
  }

  /// 並列からインラインへ替わっても、本体が文書へ替わっても、境の当たりは元の境の位置の押下を受けない。替わる前にポインタが
  /// 載っていた強調も、並列へ戻ったときに残らない（外されている間のポインタの出入りは当たりに届かない）。
  func testTheDividerHandleLeavesWithTheSideBySideDiff() throws {
    try repo.write("a.txt", "one\nTWO\nthree\nfour\n")
    let (tab, window) = tab(body: 1401)
    let pane = tab.group.view.editor
    let diff = try openSideDiff(tab, "a.txt")
    XCTAssertTrue(hit(pane, 700.5) === pane.diffDividerHandle, "前提: 並列では当たりが受ける")
    pane.diffDividerHandle.mouseEntered(
      with: .mouse(.mouseMoved, at: pane.convert(bodyPoint(pane, 700.5), to: nil), in: window))
    XCTAssertTrue(pane.diffDividerHandle.isHighlighted, "前提: ポインタが載って強調している")

    resize(window, body: 999)
    pumpMain(until: { diff.presented == .inline && pane.diffSurfaces(diff).count == 1 }, "インライン")
    XCTAssertFalse(hit(pane, 700.5) === pane.diffDividerHandle, "インラインの上に当たりが残らない")
    resize(window, body: 1401)
    pumpMain(until: { diff.presented == .side && pane.diffSurfaces(diff).count == 2 }, "並列へ戻る")
    XCTAssertFalse(pane.diffDividerHandle.isHighlighted, "並列へ戻った境に、前の強調が残らない")

    let document = try tab.group.editor.open(try caseFile("doc.swift", "let a = 1\n"), as: .pinned)
    tab.group.editor.show(document)
    tab.group.view.layoutSubtreeIfNeeded()
    XCTAssertNil(pane.diff, "前提: 本体は文書")
    XCTAssertFalse(hit(pane, 700.5) === pane.diffDividerHandle, "文書の上に当たりが残らない")
  }
}
