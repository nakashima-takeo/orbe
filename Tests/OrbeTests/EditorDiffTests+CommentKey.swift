import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe
@testable import OrbeEditorEngine

extension EditorDiffTests {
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

  func testOpeningADraftBelowATallWrappedLineScrollsItIntoView() throws {
    let tall = (0..<1500).map { "w\($0)" }.joined(separator: " ")
    let (diff, tab) = try commentedTab(
      Remote(), edit: { try self.repo.write("a.txt", "one\n\(tall)\nthree\nfour\n") })
    let pane = tab.group.view.editor
    let surface = try engine(diff.newSurface)
    let window = try XCTUnwrap(pane.window)
    window.setContentSize(NSSize(width: 900, height: 800))
    window.contentView?.layoutSubtreeIfNeeded()
    pane.focusDiff(surface)
    let layer = try XCTUnwrap(diff.comments)
    let text = try XCTUnwrap(diff.newRevision?.text ?? diff.document?.text)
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

  func testPressingTheLeadingMarkFocusesAndShowsTheNewDraft() throws {
    try assertPressingTheLeadingMarkOpensAVisibleDraft(width: 900, presents: .inline)
  }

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

  func testPressingTheLeadingMarkWhileADraftIsPrimaryMovesToTheNewDraft() throws {
    try assertPressingTheLeadingMarkMovesFromThePrimaryDraft(width: 900, presents: .inline)
  }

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
