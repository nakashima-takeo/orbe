import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 並びの主の復帰（`focusBody(of:)`・`isBodyPrimary`・`makeKey` のフラッシュ順序）。
extension SurfaceStackTextTests {
  /// `focusBody(of:)` は `nil` や未載置面でキーの行き先を無くし、今のキーの行き先を渡せば行き先を保ったまま概要テキスト・
  /// 面側 `zoneText` から選択とキャレットを変えずに本文を主へ戻す。
  func testFocusBodyNilAndIsBodyPrimaryCoverStackTextZoneTextAndNoKeySurface() throws {
    let h = try hosted()
    let thread = ThreadZone(comment: "comment A")
    thread.surface = h.a.surface
    h.a.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 0, content: .zone(thread))]))
    h.stack.flush()

    XCTAssertFalse(h.stack.isBodyPrimary, "keySurface == nil は false")
    try drag(h, TitleZone.title, from: 0, to: 4)
    XCTAssertFalse(h.stack.isBodyPrimary, "keySurface == nil かつ stackText は false")
    h.stack.focusBody(of: nil)
    XCTAssertEqual(h.stack.place.primary, .keySurface, "keySurface == nil でも stackText を安全に解除する")
    XCTAssertNil(h.stack.textSelection)
    XCTAssertFalse(h.stack.isBodyPrimary)

    h.stack.keySurface = h.a.surface
    let keep = NSRange(location: 4, length: 3)
    h.a.surface.selectedRange = keep
    XCTAssertTrue(h.stack.isBodyPrimary)

    try drag(h, TitleZone.title, from: 0, to: 4)
    XCTAssertFalse(h.stack.isBodyPrimary)
    h.stack.focusBody(of: h.stack.keySurface)
    XCTAssertTrue(h.stack.keySurface === h.a.surface, "今の keySurface を渡せば維持される")
    XCTAssertTrue(h.stack.isBodyPrimary)
    XCTAssertNil(h.stack.textSelection)
    XCTAssertTrue(h.a.surface.focused)
    XCTAssertEqual(h.a.surface.selectedRange, keep, "本文の選択を変えない")

    let entry = try XCTUnwrap(h.a.surface.zones[ObjectIdentifier(thread)])
    h.a.surface.beginZoneSelection(
      entry, text: ThreadZone.commentText, offset: 0, clicks: 2, extending: false)
    XCTAssertFalse(h.stack.isBodyPrimary, "面側 zoneText が主のとき false")
    h.stack.focusBody(of: h.stack.keySurface)
    XCTAssertTrue(h.stack.isBodyPrimary)
    XCTAssertNil(h.a.surface.zoneSelection)
    XCTAssertEqual(h.a.surface.selectedRange, keep)

    // nil を渡すとキーの行き先が外れ、離れる面の主も本文へ戻る。
    h.a.surface.beginZoneSelection(
      entry, text: ThreadZone.commentText, offset: 0, clicks: 2, extending: false)
    h.stack.focusBody(of: nil)
    XCTAssertNil(h.stack.keySurface, "focusBody(of: nil) はキーの行き先を無くす")
    XCTAssertFalse(h.stack.isBodyPrimary)
    XCTAssertFalse(h.a.surface.focused)
    XCTAssertEqual(h.a.surface.primary, .body)
    XCTAssertNil(h.a.surface.zoneSelection)

    // 並びに載っていない面を渡してもキーの行き先は無くなる。
    h.stack.keySurface = h.a.surface
    let unmounted = try openForStack("let u = 0")
    h.stack.focusBody(of: unmounted.surface)
    XCTAssertNil(h.stack.keySurface, "未載置面を渡すとキーの行き先を無くす")
    XCTAssertFalse(h.a.surface.focused)
  }

  /// `focusBody(of:)` は同一面・別面の入力欄での IME 変換を確定して本文へ戻し、中間フレームを出さずに選択と入力文脈を揃える。
  func testFocusBodyCommitsFieldsAcrossSameAndDifferentSurfaces() throws {
    let h = try hosted()
    let b = try openForStack((0..<20).map { "let b\($0) = \($0)" }.joined(separator: "\n"))
    let fieldA = attachField(id: "replyA", comment: "comment A", to: h.a.surface)
    let fieldB = attachField(id: "replyB", comment: "comment B", to: b.surface)
    h.stack.setSections(
      [
        StackSection(id: "lead", body: .picture(h.lead)),
        StackSection(id: "a", body: .surface(h.a.surface)),
        StackSection(id: "b", body: .surface(b.surface)),
      ], layout: StackLayout())
    h.stack.flush()
    let view = h.stack.place.view

    h.stack.keySurface = h.a.surface
    let (keepA, keepB) = (NSRange(location: 4, length: 3), NSRange(location: 2, length: 4))
    h.a.surface.selectedRange = keepA
    b.surface.selectedRange = keepB

    h.a.surface.focus(fieldA)
    XCTAssertFalse(h.stack.isBodyPrimary, "入力欄が主のとき false")
    view.setMarkedText(
      "あ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    h.stack.focusBody(of: h.a.surface)
    XCTAssertTrue(h.stack.isBodyPrimary)
    XCTAssertFalse(view.hasMarkedText(), "同一面入力欄の変換が確定される")
    XCTAssertEqual(fieldA.string, "あ")
    XCTAssertEqual(h.a.surface.selectedRange, keepA)
    XCTAssertTrue(view.inputContext === h.a.surface.bodySite.inputContext)

    b.surface.focus(fieldB)
    h.a.surface.focus(fieldA)
    h.stack.keySurface = h.a.surface
    h.stack.flush()
    view.setMarkedText(
      "い", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    var leftWhileUnfocused = false
    fieldA.didChangePrimary = { _, isPrimary in
      if !isPrimary { leftWhileUnfocused = !h.a.surface.focused }
    }
    let revision = h.stack.place.box.revision
    h.stack.focusBody(of: b.surface)
    XCTAssertEqual(h.stack.place.box.revision, revision, "遷移途中で中間フレームを即時 flush しない")
    XCTAssertTrue(leftWhileUnfocused, "離れる面の入力欄解除は非フォーカス後に行う")
    XCTAssertTrue(h.stack.keySurface === b.surface)
    XCTAssertTrue(h.stack.isBodyPrimary)
    XCTAssertEqual(h.a.surface.primary, .body, "元の面の入力欄も本文へ戻る")
    XCTAssertEqual(b.surface.primary, .body, "対象面の入力欄も本文へ戻る")
    XCTAssertEqual(fieldA.string, "あい", "元の面の入力欄の変換が確定される")
    XCTAssertFalse(view.hasMarkedText())
    XCTAssertEqual(b.surface.selectedRange, keepB)
    XCTAssertTrue(b.surface.focused)
    XCTAssertFalse(h.a.surface.focused)
    XCTAssertTrue(view.inputContext === b.surface.bodySite.inputContext)
    XCTAssertFalse(h.a.surface.drawn.caret.focused)
    XCTAssertTrue(b.surface.drawn.caret.focused)
  }

  private func attachField(id: AnyHashable, comment: String, to surface: MetalTextSurface)
    -> ZoneTextField
  {
    let field = ZoneTextField(id: id, style: ThreadZone.fieldStyle())
    let thread = ThreadZone(comment: comment, field: field)
    thread.surface = surface
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 0, content: .zone(thread))]))
    return field
  }

  /// ⌘D 継続中に `makeKey` で別面へ移っても、フォーカス更新より前に即時 `flush()` が走らない。
  func testMakeKeyFocusDidLeaveDoesNotFlushBeforeUpdatingFocus() throws {
    let h = try hosted()
    let b = try openForStack((0..<20).map { "let b\($0) = \($0)" }.joined(separator: "\n"))
    h.stack.setSections(
      [
        StackSection(id: "lead", body: .picture(h.lead)),
        StackSection(id: "a", body: .surface(h.a.surface)),
        StackSection(id: "b", body: .surface(b.surface)),
      ], layout: StackLayout())
    h.stack.keySurface = h.a.surface
    h.a.surface.selectedRange = NSRange(location: 0, length: 0)
    h.stack.place.view.addSelectionToNextFindMatch(nil)
    h.stack.flush()
    XCTAssertNotNil(h.a.surface.searchContinuation, "前提: ⌘D の続きがある")

    let revision = h.stack.place.box.revision
    h.stack.keySurface = b.surface
    XCTAssertEqual(
      h.stack.place.box.revision, revision, "makeKey 内の focusDidLeave が即時 flush を起こさない")
    XCTAssertNil(h.a.surface.searchContinuation)
    XCTAssertFalse(h.a.surface.drawn.caret.focused)
    XCTAssertTrue(b.surface.drawn.caret.focused)
  }
}
