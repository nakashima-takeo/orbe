import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 並びの主の復帰（`focusBody(of:)`・`isBodyPrimary`）と操作契約。
extension SurfaceStackTextTests {
  /// `focusBody(of: nil)` は `keySurface == nil` でも `.stackText` を安全に解除し、概要テキスト選択中や面側 `zoneText`
  /// 選択中でも選択とキャレットを変えずに本文を主へ戻す。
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
    h.stack.focusBody(of: nil)
    XCTAssertTrue(h.stack.isBodyPrimary)
    XCTAssertNil(h.stack.textSelection)
    XCTAssertTrue(h.a.surface.focused)
    XCTAssertEqual(h.a.surface.selectedRange, keep, "本文の選択を変えない")

    let entry = try XCTUnwrap(h.a.surface.zones[ObjectIdentifier(thread)])
    h.a.surface.beginZoneSelection(
      entry, text: ThreadZone.commentText, offset: 0, clicks: 2, extending: false)
    XCTAssertFalse(h.stack.isBodyPrimary, "面側 zoneText が主のとき false")
    h.stack.focusBody(of: nil)
    XCTAssertTrue(h.stack.isBodyPrimary)
    XCTAssertNil(h.a.surface.zoneSelection)
    XCTAssertEqual(h.a.surface.selectedRange, keep)
  }

  /// `focusBody(of:)` は同一面・別面の入力欄での IME 変換を確定して本文へ戻し、選択を変えずに入力文脈を揃える。
  func testFocusBodyCommitsFieldsAcrossSameAndDifferentSurfaces() throws {
    let h = try hosted()
    let b = try openForStack((0..<20).map { "let b\($0) = \($0)" }.joined(separator: "\n"))
    let fieldA = ZoneTextField(id: "replyA", style: ThreadZone.fieldStyle())
    let threadA = ThreadZone(comment: "comment A", field: fieldA)
    threadA.surface = h.a.surface
    h.a.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 0, content: .zone(threadA))]))
    let fieldB = ZoneTextField(id: "replyB", style: ThreadZone.fieldStyle())
    let threadB = ThreadZone(comment: "comment B", field: fieldB)
    threadB.surface = b.surface
    b.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 0, content: .zone(threadB))]))
    h.stack.setSections(
      [
        StackSection(id: "lead", body: .picture(h.lead)),
        StackSection(id: "a", body: .surface(h.a.surface)),
        StackSection(id: "b", body: .surface(b.surface)),
      ], layout: StackLayout())
    h.stack.flush()
    let view = h.stack.place.view

    h.stack.keySurface = h.a.surface
    let keepA = NSRange(location: 4, length: 3)
    h.a.surface.selectedRange = keepA
    let keepB = NSRange(location: 2, length: 4)
    b.surface.selectedRange = keepB

    h.a.surface.focus(fieldA)
    XCTAssertFalse(h.stack.isBodyPrimary, "入力欄が主のとき false")
    view.setMarkedText(
      "あ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(view.hasMarkedText())
    h.stack.focusBody(of: h.a.surface)
    XCTAssertTrue(h.stack.isBodyPrimary)
    XCTAssertFalse(view.hasMarkedText(), "同一面入力欄の変換が確定される")
    XCTAssertEqual(fieldA.string, "あ")
    XCTAssertEqual(h.a.surface.selectedRange, keepA)
    XCTAssertTrue(view.inputContext === h.a.surface.bodySite.inputContext)

    b.surface.focus(fieldB)
    h.a.surface.focus(fieldA)
    h.stack.keySurface = h.a.surface
    view.setMarkedText(
      "い", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    h.stack.focusBody(of: b.surface)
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
  }
}
