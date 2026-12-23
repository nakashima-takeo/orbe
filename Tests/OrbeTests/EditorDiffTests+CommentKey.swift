import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

/// PR の画面のキー c と行の頭の「＋」——キー c は、焦点のある差分の面の本文の、キャレットの行か選択の行の範囲に、新しい
/// コメントの欄を開く。コメントの欄で打っている間は字として入る。「＋」は、その行に欄を開き、開いた欄の入力欄を主にする。
///
/// 壊れると何が起きるか: マウスなしではコメントを始められない。返信を打っている最中に c を打つと欄が開いて字が入らない。選択の
/// 最後の行の次の行頭まで選んだときに、1 行多い範囲の欄が開く。折り返した高い行で欄を開くと、欄が画面の外に開いて、何も
/// 起きなかったように見える。「＋」で開いた欄に焦点が入らず、打っても字が入らない。別の欄が主のときに「＋」を押すと、
/// 開いた欄がすぐ閉じ、焦点が前の欄へ戻る・前の欄に打った字が欄ごと消える。
extension EditorDiffTests {
  /// キャレットの行に 1 行の欄が、選択があればその行の範囲の欄が開く（選択が行頭で終わっていれば、その行は含めない）。
  func testCOpensADraftOnTheCaretLineOrTheSelectedLines() throws {
    let (diff, tab) = try commentedTab(Remote())
    let pane = tab.group.view.editor
    let surface = try engine(diff.newSurface)
    let window = try XCTUnwrap(pane.window)
    pane.focusDiff(surface)
    let layer = try XCTUnwrap(diff.comments)
    let text = try XCTUnwrap(diff.newRevision?.text ?? diff.document?.text)

    surface.selectedRange = NSRange(location: text.lineStart(1) + 1, length: 0)
    XCTAssertTrue(pane.handleCommentKey(.key("c", [])))
    XCTAssertNotNil(layer.draft(at: .at(.new, 1)), "キャレットの行")

    pane.focusDiff(surface)
    surface.selectedRange = NSRange(
      location: text.lineStart(0), length: text.lineStart(3) - text.lineStart(0))
    XCTAssertTrue(pane.handleCommentKey(.key("c", [])))
    XCTAssertNotNil(
      layer.draft(
        at: DiffLineRange(
          start: DiffLine(version: .new, line: 0), end: DiffLine(version: .new, line: 2))),
      "行頭で終わる選択は、その行を含めない")
    XCTAssertFalse(pane.handleCommentKey(.key("c")), "⌘c は扱わない")
  }

  /// 見えている高さより高く折り返した行にキャレットを置いて c を押すと、行の最後の段の下に開いた欄の全部が、見えている範囲に
  /// 入る。欄が見えている間に同じ行の「＋」を押しても位置は動かず、欄が見えない所へスクロールしてから押すと、欄がまた
  /// 見える所へ来る。
  func testOpeningADraftBelowATallWrappedLineScrollsItIntoView() throws {
    let tall = (0..<1500).map { "w\($0)" }.joined(separator: " ")
    let (diff, tab) = try commentedTab(
      Remote(), edit: { try self.repo.write("a.txt", "one\n\(tall)\nthree\nfour\n") })
    let pane = tab.group.view.editor
    let surface = try engine(diff.newSurface)
    let window = try XCTUnwrap(pane.window)
    // 欄の高さが見えている高さの半分より低くなる高さにする（中央へスクロールする見せ方と、最小限にスクロールする見せ方の位置が分かれる）。
    window.setContentSize(NSSize(width: 900, height: 800))
    window.contentView?.layoutSubtreeIfNeeded()
    pane.focusDiff(surface)
    let layer = try XCTUnwrap(diff.comments)
    let text = try XCTUnwrap(diff.newRevision?.text ?? diff.document?.text)
    // 欄 `zone` の絵の全部が、見えている範囲に入っているか。
    let shows = { (zone: PrCommentZone) -> Bool in
      surface.flush()
      guard let block = surface.rows.block(ofZone: ObjectIdentifier(zone)) else { return false }
      let lineHeight = surface.rows.lineHeight
      let (first, visible) = surface.viewportLines
      let top = surface.rows.top(ofBlock: block)
      return top >= Double(first) * lineHeight - 0.5
        && top + surface.rows.heights[block] <= Double(first + visible) * lineHeight + 0.5
    }
    surface.flush()
    XCTAssertGreaterThan(
      Double(surface.rows.segments(ofLine: 1)), Double(surface.viewportLines.visible),
      "前提: 行 1 は見えている高さより高い")

    surface.selectedRange = NSRange(location: text.lineStart(1) + 1, length: 0)
    XCTAssertTrue(pane.handleCommentKey(.key("c", [])))
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 1)))
    XCTAssertTrue(shows(draft), "開いた欄の全部が見える")
    let block = try XCTUnwrap(surface.rows.block(ofZone: ObjectIdentifier(draft)))
    let viewport = Double(surface.viewportLines.visible) * surface.rows.lineHeight
    XCTAssertLessThan(surface.rows.heights[block], viewport / 2, "前提: 欄は見えている高さの半分より低い")

    surface.scroll(toFirstLine: surface.viewportLines.first + 1)
    XCTAssertTrue(shows(draft), "前提: 1 行スクロールしても欄は見えている")
    let shown = surface.scrollPosition.y
    layer.surface(surface, didMarkFrom: .document(1), to: .document(1))
    surface.flush()
    XCTAssertEqual(surface.scrollPosition.y, shown, "欄が見えていれば、位置は動かない")

    surface.scroll(toFirstLine: 0)
    XCTAssertFalse(shows(draft), "前提: 先頭へ戻すと欄は見えない")
    layer.surface(surface, didMarkFrom: .document(1), to: .document(1))
    XCTAssertTrue(shows(draft), "開いている欄に焦点を入れても、欄の全部が見える")
  }

  /// 行の頭の「＋」を押して離すと（面は、自分の取引の中で受け手へ知らせる）、開いた欄の入力欄が主になり、欄の全部が
  /// 見えている範囲に入る。
  func testPressingTheLeadingMarkFocusesAndShowsTheNewDraft() throws {
    try assertPressingTheLeadingMarkOpensAVisibleDraft(width: 900, presents: .inline)
  }

  /// 並列でも、行の頭の「＋」を押して離すと、開いた欄の入力欄が主になり、欄の全部が見えている範囲に入る。
  func testPressingTheLeadingMarkInASideBySideDiffFocusesAndShowsTheNewDraft() throws {
    try assertPressingTheLeadingMarkOpensAVisibleDraft(width: Self.sideWidth, presents: .side)
  }

  private func assertPressingTheLeadingMarkOpensAVisibleDraft(
    width: CGFloat, presents mode: EditorDiff.Mode
  ) throws {
    let tall = (0..<1500).map { "w\($0)" }.joined(separator: " ")
    let (diff, tab) = try commentedTab(
      Remote(), edit: { try self.repo.write("a.txt", "one\n\(tall)\nthree\nfour\n") })
    let window = try XCTUnwrap(tab.group.view.editor.window)
    window.setContentSize(NSSize(width: width, height: 800))
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(diff.presented, mode, "前提: 幅で見せ方が決まる")
    let surface = try engine(diff.newSurface)
    let layer = try XCTUnwrap(diff.comments)
    surface.flush()
    let lineCount = try XCTUnwrap(diff.newRevision?.text ?? diff.document?.text).lineCount
    let spot = try XCTUnwrap(surface.rows.spot(of: .document(1), lineCount: lineCount))
    surface.beginLeadingMarkDrag(spot)
    surface.finishLeadingMarkDrag()
    let draft = try XCTUnwrap(layer.draft(at: .at(.new, 1)))
    XCTAssertTrue(draft.composer.isPrimary, "開いた欄の入力欄が主")
    surface.flush()
    let block = try XCTUnwrap(surface.rows.block(ofZone: ObjectIdentifier(draft)))
    let lineHeight = surface.rows.lineHeight
    let (first, visible) = surface.viewportLines
    let top = surface.rows.top(ofBlock: block)
    XCTAssertGreaterThanOrEqual(top, Double(first) * lineHeight - 0.5)
    XCTAssertLessThanOrEqual(
      top + surface.rows.heights[block], Double(first + visible) * lineHeight + 0.5, "欄の全部が見える")
  }

  /// 欄の入力欄が主のまま、別の行の「＋」を押して離すと、開いた欄の入力欄が主になり、前の欄は、字があれば残り、空なら
  /// 閉じる。
  func testPressingTheLeadingMarkWhileADraftIsPrimaryMovesToTheNewDraft() throws {
    try assertPressingTheLeadingMarkMovesFromThePrimaryDraft(width: 900, presents: .inline)
  }

  /// 並列でも、欄の入力欄が主のまま別の行の「＋」を押して離すと、開いた欄の入力欄が主になり、前の欄は、字があれば残り、
  /// 空なら閉じる。
  func testPressingTheLeadingMarkInASideBySideDiffWhileADraftIsPrimaryMovesToTheNewDraft() throws {
    try assertPressingTheLeadingMarkMovesFromThePrimaryDraft(
      width: Self.sideWidth, presents: .side)
  }

  private func assertPressingTheLeadingMarkMovesFromThePrimaryDraft(
    width: CGFloat, presents mode: EditorDiff.Mode
  ) throws {
    let (diff, tab) = try commentedTab(Remote())
    let window = try XCTUnwrap(tab.group.view.editor.window)
    window.setContentSize(NSSize(width: width, height: 800))
    window.contentView?.layoutSubtreeIfNeeded()
    XCTAssertEqual(diff.presented, mode, "前提: 幅で見せ方が決まる")
    let surface = try engine(diff.newSurface)
    let layer = try XCTUnwrap(diff.comments)
    surface.flush()
    let lineCount = try XCTUnwrap(diff.newRevision?.text ?? diff.document?.text).lineCount
    let press = { (line: Int) throws in
      let spot = try XCTUnwrap(surface.rows.spot(of: .document(line), lineCount: lineCount))
      surface.beginLeadingMarkDrag(spot)
      surface.finishLeadingMarkDrag()
    }
    try press(1)
    let written = try XCTUnwrap(layer.draft(at: .at(.new, 1)))
    surface.replaceText(of: written.composer.field, with: "残る")
    XCTAssertTrue(written.composer.isPrimary, "前提: 字のある欄の入力欄が主")
    try press(3)
    XCTAssertEqual(layer.draft(at: .at(.new, 3))?.composer.isPrimary, true, "開いた欄の入力欄が主")
    XCTAssertIdentical(layer.draft(at: .at(.new, 1)), written, "字のある欄は残る")
    XCTAssertFalse(written.composer.isPrimary, "字のある欄の入力欄は主でなくなる")
    try press(0)
    XCTAssertEqual(layer.draft(at: .at(.new, 0))?.composer.isPrimary, true, "開いた欄の入力欄が主")
    XCTAssertNil(layer.draft(at: .at(.new, 3)), "空の欄は閉じる")
  }

  /// 並びに焦点がある間に画面が先に受けるキー（v・c）は、並びが見せた区画を忘れる。
  func testKeysTakenByThePaneForgetTheRevealedSection() throws {
    let (diff, tab) = try commentedTab(Remote())
    let pane = tab.group.view.editor
    let stack = try XCTUnwrap(pane.diffList?.stack as? MetalSurfaceStack)
    let surface = try engine(diff.newSurface)
    pane.focusDiff(surface)
    let keys: [(String, (NSEvent) -> Bool)] = [
      ("v", pane.handleViewedKey), ("c", pane.handleCommentKey),
    ]
    for (key, handle) in keys {
      surface.reveal(from: RowPosition(line: 0), to: RowPosition(line: 1), policy: .minimal)
      stack.place.flush()
      XCTAssertNotNil(stack.revealed, "前提: \(key)")
      XCTAssertTrue(handle(.key(key, [])), "前提: \(key) が効く")
      XCTAssertNil(stack.revealed, key)
    }
  }

  /// 欄で打っている間は、c を扱わない（字として欄に入る）。
  func testCIsTypedIntoACommentField() throws {
    let (diff, tab) = try commentedTab(Remote())
    let pane = tab.group.view.editor
    let surface = try engine(diff.newSurface)
    let window = try XCTUnwrap(pane.window)
    pane.focusDiff(surface)
    let layer = try XCTUnwrap(diff.comments)
    layer.surface(surface, didMarkFrom: .document(1), to: .document(1))
    XCTAssertNotNil(layer.draft(at: .at(.new, 1)), "前提: 欄にフォーカス")
    XCTAssertFalse(pane.handleCommentKey(.key("c", [])))
  }

  /// 並列の左の面に焦点があれば、c は古い側の行に欄を開く。
  func testCOnTheLeftSideOpensADraftOnTheOldSide() throws {
    let (diff, tab) = try commentedTab(Remote())
    let pane = tab.group.view.editor
    let window = try XCTUnwrap(pane.window)
    let layer = try XCTUnwrap(diff.comments)
    resize(window, width: Self.sideWidth)
    pumpMain(until: { diff.oldSurface != nil && layer.isSettled }, "並列の 2 面が揃う")
    let surface = try engine(diff.oldSurface)
    let text = try XCTUnwrap(diff.old?.text)
    pane.focusDiff(surface)
    surface.selectedRange = NSRange(location: text.lineStart(2), length: 0)
    XCTAssertTrue(pane.handleCommentKey(.key("c", [])))
    XCTAssertNotNil(layer.draft(at: .at(.old, 2)), "左の面の行は古い側の行")
    XCTAssertNil(layer.draft(at: .at(.new, 2)))
  }

  /// c で欄を開いた後、押し続けて届く c のキーリピートは、監視が捨てて欄に入らない。キーを離した後の c（キーリピートで
  /// ない打鍵）からは、欄の打鍵として届き、そのキーリピートも捨てない。
  func testHoldingCAfterOpeningADraftDoesNotTypeIntoIt() throws {
    let (diff, tab) = try commentedTab(Remote())
    let pane = tab.group.view.editor
    let surface = try engine(diff.newSurface)
    let window = try XCTUnwrap(pane.window)
    pane.focusDiff(surface)
    let text = try XCTUnwrap(diff.newRevision?.text ?? diff.document?.text)
    surface.selectedRange = NSRange(location: text.lineStart(1) + 1, length: 0)
    XCTAssertTrue(pane.handleCommentKey(.key("c", [])))
    XCTAssertNotNil(diff.comments?.draft(at: .at(.new, 1)), "前提: 欄が開き、焦点が欄に移る")
    let repeated = NSEvent.key("c", [], isRepeat: true)
    XCTAssertFalse(pane.handleCommentKey(repeated), "前提: 欄にいる間は、キー c として扱わない")
    XCTAssertTrue(pane.keyRepeatIsSwallowed(repeated), "欄を開いた c の押し続けは捨てる")
    XCTAssertFalse(pane.keyRepeatIsSwallowed(.key("c", [])), "キーを離した後の c は届く")
    XCTAssertFalse(pane.keyRepeatIsSwallowed(repeated), "欄で打ち始めた c の押し続けは捨てない")
  }
}
