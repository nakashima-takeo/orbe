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

  /// `stackTextDidTakePrimary()` はキーの行き先の面の IME 変換を確定し、⌘D の続きを終え、面側 `zoneText` 選択を解除する。
  func testStackTextTakingPrimaryCommitsCompositionEndsFindNextAndClearsZoneText() throws {
    let h = try hosted()
    let thread = ThreadZone(comment: "inline comment")
    thread.surface = h.a.surface
    h.a.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 0, content: .zone(thread))]))
    h.stack.keySurface = h.a.surface
    h.stack.flush()
    let view = h.stack.place.view

    // 1. IME 変換中に並びの絵の文を選ぶと変換が確定される。
    view.setMarkedText(
      "か", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(view.hasMarkedText())
    try drag(h, TitleZone.title, from: 0, to: 4)
    XCTAssertFalse(h.a.surface.editor.isComposing, "変換が確定される")
    XCTAssertTrue(text(h.a.document).hasPrefix("かlet a0"))

    // 2. ⌘D の続き中に並びの絵の文を選ぶと `focusDidLeave()` で続きが終わる。
    h.stack.focusBody(of: h.a.surface)
    h.a.surface.selectedRange = NSRange(location: 0, length: 0)
    view.addSelectionToNextFindMatch(nil)
    XCTAssertNotNil(h.a.surface.searchContinuation, "前提: ⌘D の続きがある")
    try drag(h, TitleZone.title, from: 0, to: 4)
    XCTAssertNil(h.a.surface.searchContinuation, "並びの絵の文が主を取ると ⌘D の続きが終わる")

    // 3. 面側の絵の差し込みの文（.zoneText）を選択中に並びの絵の文を選ぶと面側選択が解ける。
    h.stack.focusBody(of: h.a.surface)
    let entry = try XCTUnwrap(h.a.surface.zones[ObjectIdentifier(thread)])
    h.a.surface.beginZoneSelection(
      entry, text: ThreadZone.commentText, offset: 0, clicks: 2, extending: false)
    XCTAssertEqual(h.a.surface.primary, .zoneText)
    XCTAssertNotNil(h.a.surface.zoneSelection)
    try drag(h, TitleZone.title, from: 0, to: 4)
    XCTAssertEqual(h.stack.place.primary, .stackText)
    XCTAssertEqual(h.a.surface.primary, .body, "面側の zoneText が解除される")
    XCTAssertNil(h.a.surface.zoneSelection)
    XCTAssertEqual(copyString(h), "Spel")
  }

  /// 選んだまとまりの層と原点が変わらない描き直し（`.unchanged`）では選択矩形キャッシュを再計算せず、原点が動いた
  /// `.moved` のみ再計算して選択解除で空にする。
  func testSelectionRectsCacheSkipsUnchangedRepaintAndRecomputesWhenMoved() throws {
    let h = try hosted()
    let layered = LayeredTextZone()
    h.stack.setSections(
      [
        StackSection(id: "lead", body: .picture(layered)),
        StackSection(id: "a", body: .surface(h.a.surface)),
      ], layout: StackLayout())
    h.stack.flush()

    try mouse(h, .leftMouseDown, at: point(h, in: layered, LayeredTextZone.id, 0))
    try mouse(h, .leftMouseDragged, at: point(h, in: layered, LayeredTextZone.id, 5))
    try mouse(h, .leftMouseUp, at: point(h, in: layered, LayeredTextZone.id, 5))
    h.stack.flush()
    let originalRects = h.stack.textSelectionRects
    XCTAssertFalse(originalRects.isEmpty)

    let sentinel = [CGRect(x: 999, y: 999, width: 1, height: 1)]
    h.stack.textSelectionRects = sentinel
    layered.hovered = true
    h.stack.redrawZone(layered)
    h.stack.flush()
    XCTAssertEqual(h.stack.textSelectionRects, sentinel, ".unchanged では選択矩形を再計算しない")
    let published = h.stack.place.box.read { $0.textSelection?.rects }
    XCTAssertEqual(published, sentinel, "textSelectionMaterial もキャッシュを返す")

    layered.textOrigin = CGPoint(x: 0, y: 30)
    h.stack.redrawZone(layered)
    h.stack.flush()
    XCTAssertNotEqual(h.stack.textSelectionRects, sentinel, ".moved では選択矩形を再計算する")
    XCTAssertEqual(
      h.stack.textSelectionRects.first?.minY ?? 0, (originalRects.first?.minY ?? 0) + 30,
      accuracy: 0.01)

    h.stack.place.view.cancelOperation(nil)
    XCTAssertTrue(h.stack.textSelectionRects.isEmpty, "選択解除でキャッシュを空にする")
  }

  /// 絵の余白クリックで既に選択があれば解除し、焦点非移動は維持する（`keySurface == nil` でも解除する）。
  func testClickingPictureSpaceClearsSelectionWithoutTakingFocus() throws {
    let h = try hosted()
    h.stack.keySurface = h.a.surface
    try drag(h, TitleZone.title, from: 0, to: 4)
    XCTAssertEqual(h.stack.place.primary, .stackText)
    let space = CGPoint(x: 700, y: 90)
    XCTAssertTrue(h.stack.place.view.takesNoFocus(at: space), "余白は焦点を取らない契約を維持")

    try mouse(h, .leftMouseDown, at: space)
    try mouse(h, .leftMouseUp, at: space)
    XCTAssertEqual(h.stack.place.primary, .keySurface, "余白クリックで選択が解ける")
    XCTAssertNil(h.stack.textSelection)
    XCTAssertTrue(h.a.surface.focused)

    let empty = try hosted(withSurface: false)
    try drag(empty, TitleZone.title, from: 0, to: 4)
    XCTAssertNotNil(empty.stack.textSelection)
    try mouse(empty, .leftMouseDown, at: space)
    try mouse(empty, .leftMouseUp, at: space)
    XCTAssertEqual(empty.stack.place.primary, .keySurface, "0 件 PR でも余白クリックで選択が解ける")
    XCTAssertNil(empty.stack.textSelection)
  }

  /// 選べる文に重なる押せる場所は 4pt 以内の動きなら押下のまま、4pt を越えるドラッグで選択へ切り替わり焦点を取る。
  func testOverlappingButtonPressesWithinSlopAndSelectsPastFourPoints() throws {
    let h = try hosted()
    let other = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
    let window = try XCTUnwrap(h.stack.place.view.window)
    window.contentView?.addSubview(other)
    window.makeFirstResponder(other)
    let down = TitleZone.overlapPoint
    XCTAssertTrue(h.stack.place.view.takesNoFocus(at: down), "押下自体はボタン優先で焦点を取らない")

    try mouse(h, .leftMouseDown, at: down)
    try mouse(h, .leftMouseDragged, at: CGPoint(x: down.x + 3, y: down.y))
    try mouse(h, .leftMouseUp, at: CGPoint(x: down.x + 3, y: down.y))
    XCTAssertEqual(h.lead.pressedButtons, ["btn"], "4pt 以内は押下になる")
    XCTAssertNil(h.stack.textSelection)
    XCTAssertFalse(window.firstResponder === h.stack.responder, "押下では焦点を奪わない")

    try mouse(h, .leftMouseDown, at: down)
    try mouse(h, .leftMouseDragged, at: CGPoint(x: down.x + 40, y: down.y))
    try mouse(h, .leftMouseUp, at: CGPoint(x: down.x + 40, y: down.y))
    XCTAssertEqual(h.lead.pressedButtons, ["btn"], "4pt 超のドラッグでは押下を通知しない")
    XCTAssertEqual(h.stack.place.primary, .stackText)
    XCTAssertTrue(window.firstResponder === h.stack.responder, "選択へ切り替わったら焦点を取る")
    XCTAssertFalse(copyString(h)?.isEmpty ?? true, "ドラッグした範囲がコピーできる")
  }

  /// 並びの絵の選べる文の上での右クリックは、`stack.host` のメニューからコピー項目だけを返し（Writing Tools 抑止）、
  /// 変換確定・焦点取得・選択内の維持・選択外や別まとまりでの選択解除を行う（押せる場所・余白では nil）。
  func testRightClickOnPictureTextReturnsCopyOnlyMenuAndTakesFocus() throws {
    let h = try hosted()
    let host = CutCopyPasteHost()
    h.stack.host = host
    h.stack.keySurface = h.a.surface
    let view = h.stack.place.view
    let window = try XCTUnwrap(view.window)

    // 変換中に題を右クリックすると確定し、コピーだけのメニューを返す（未選択のため無効）。
    view.setMarkedText(
      "き", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    let emptyMenu = try XCTUnwrap(rightClick(h, at: point(h, TitleZone.title, 2)))
    XCTAssertFalse(h.a.surface.editor.isComposing, "右クリック前に変換が確定される")
    XCTAssertEqual(emptyMenu.items.map(\.action), [#selector(MetalTextView.copy(_:))])
    XCTAssertEqual(emptyMenu.items.map(\.title), ["CopyFromHost"])
    XCTAssertFalse(emptyMenu.automaticallyInsertsWritingToolsItems)
    XCTAssertFalse(view.validateMenuItem(emptyMenu.items[0]), "空選択ではコピーは無効")
    XCTAssertEqual(h.stack.place.primary, .stackText)

    // 焦点が外にある状態から右クリックすると並びの view に焦点を取る。
    let other = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
    window.contentView?.addSubview(other)
    window.makeFirstResponder(other)
    XCTAssertFalse(window.firstResponder === view, "前提: 焦点は別のコントロールにある")
    let refocused = try XCTUnwrap(rightClick(h, at: point(h, TitleZone.title, 2)))
    XCTAssertTrue(window.firstResponder === view, "右クリックで並びの view に焦点を取る")
    XCTAssertFalse(refocused.automaticallyInsertsWritingToolsItems)

    // 選択内を右クリックすると選択を保ちコピーが有効になる。
    try drag(h, TitleZone.title, from: 0, to: 5)
    let insideMenu = try XCTUnwrap(rightClick(h, at: point(h, TitleZone.title, 2)))
    XCTAssertEqual(insideMenu.items.map(\.action), [#selector(MetalTextView.copy(_:))])
    XCTAssertFalse(insideMenu.automaticallyInsertsWritingToolsItems)
    XCTAssertTrue(view.validateMenuItem(insideMenu.items[0]))
    XCTAssertEqual(copyString(h), "Spell", "選択内の右クリックは選択を保つ")

    // 同じまとまりの選択外を右クリックすると既存選択が解けて空選択になる。
    let outsideMenu = try XCTUnwrap(rightClick(h, at: point(h, TitleZone.title, 10)))
    XCTAssertFalse(outsideMenu.automaticallyInsertsWritingToolsItems)
    XCTAssertFalse(view.validateMenuItem(outsideMenu.items[0]), "選択外の右クリックで空選択に戻る")
    XCTAssertNil(copyString(h))

    // 別まとまりを右クリックしても既存選択が解けて空選択になる。
    try drag(h, TitleZone.title, from: 0, to: 5)
    let otherTextMenu = try XCTUnwrap(rightClick(h, at: point(h, TitleZone.body, 2)))
    XCTAssertFalse(otherTextMenu.automaticallyInsertsWritingToolsItems)
    XCTAssertFalse(view.validateMenuItem(otherTextMenu.items[0]), "別まとまりの右クリックで空選択に戻る")
    XCTAssertNil(copyString(h))

    // 押せる場所と余白ではメニューを出さない。
    XCTAssertNil(try rightClick(h, at: TitleZone.overlapPoint), "押せる場所の上はメニューを出さない")
    XCTAssertNil(try rightClick(h, at: CGPoint(x: 700, y: 90)), "余白の上はメニューを出さない")
  }

  /// `keySurface == nil`（0 件 PR 等）でも `stack.host` からコピー項目だけのメニューを返し、`host == nil` では `nil` を返す。
  func testRightClickOnPictureTextUsesStackHostWithoutKeySurfaceAndReturnsNilWithoutHost() throws {
    let empty = try hosted(withSurface: false)
    try drag(empty, TitleZone.title, from: 0, to: 5)
    XCTAssertNil(
      try rightClick(empty, at: point(empty, TitleZone.title, 2)), "host が未設定なら nil を返す")
    XCTAssertEqual(copyString(empty), "Spell", "host 未設定の右クリックは既存選択を壊さない")

    let host = CutCopyPasteHost()
    empty.stack.host = host
    let menu = try XCTUnwrap(rightClick(empty, at: point(empty, TitleZone.title, 2)))
    XCTAssertEqual(menu.items.map(\.action), [#selector(MetalTextView.copy(_:))])
    XCTAssertEqual(menu.items.map(\.title), ["CopyFromHost"])
    XCTAssertFalse(menu.automaticallyInsertsWritingToolsItems)
    XCTAssertTrue(empty.stack.place.view.validateMenuItem(menu.items[0]))
    XCTAssertEqual(copyString(empty), "Spell")
  }

  private func rightClick(_ h: Hosted, at point: CGPoint) throws -> NSMenu? {
    let view = h.stack.place.view
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: view.convert(point, to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: view.window?.windowNumber ?? 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    return view.menu(for: event)
  }
}

@MainActor
private final class CutCopyPasteHost: TextSurfaceHost {
  func openFiles(_ urls: [URL]) {}
  func insertionText(forFiles urls: [URL]) -> String { "" }
  func openLink(_ url: URL) {}
  func consumeEscape() -> Bool { false }

  func contextMenu() -> NSMenu {
    let menu = NSMenu()
    menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "")
    menu.addItem(withTitle: "CopyFromHost", action: #selector(NSText.copy(_:)), keyEquivalent: "")
    menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "")
    return menu
  }
}

/// 選べる文の層を不変のまま使い回し、ホバー箱の層だけを作り直す絵（`textOrigin` 変更で `.moved` を起こせる）。
@MainActor
private final class LayeredTextZone: SurfaceZone {
  static let id: AnyHashable = "layered"
  private let textLayer = ZoneLayer(
    texts: [
      ZoneText.laid(id, ThreadZone.content("Cached selection"), origin: CGPoint(x: 10, y: 24))
    ]
  )
  var hovered = false
  var textOrigin = CGPoint.zero

  func picture(width: CGFloat) -> ZonePicture {
    let badge = ZoneLayer(elements: [
      .box(
        ZoneBox(
          frame: CGRect(x: 600, y: 4, width: 20, height: 20),
          fill: hovered ? NSColor.white : NSColor.gray))
    ])
    return ZonePicture(height: 100, layers: [(textOrigin, textLayer), (.zero, badge)])
  }

  func zone(_ event: ZoneEvent) {}
}
