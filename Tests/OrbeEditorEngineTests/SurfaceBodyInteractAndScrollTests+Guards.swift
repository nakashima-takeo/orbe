import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// `didInteractWithBodyOf` の発火境界（焦点喪失・見出し選べる文・`ZoneTextField`・`zoneText`・
/// 無視されるべき `setMarkedText`／`unmarkText` での非発火、本文右クリック選択内／外での発火、
/// undo/redo・⌘U での発火）および `.foldBand` 右クリック抑止を確かめる。
extension SurfaceBodyInteractAndScrollTests {
  /// ⌘D 継続中（`continuation != nil`）や IME 変換中（`isComposing == true`）に `resignFirstResponder()`・
  /// 見出しの選べる文・`ZoneTextField`・`zoneText` クリックで焦点や主が移っても `didInteractWithBodyOf` が誤発火しないこと。
  func testBodyInteractDoesNotFireOnFocusLossOrNonBodyPrimarySwitches() throws {
    let env = try makeFocusSwitchEnv()
    let (surface, stack, window, recorder, other) = (
      env.opened.surface, env.stack, env.window, env.recorder, env.other
    )
    let view = stack.place.view

    func armContinuationAndComposition() {
      window.makeFirstResponder(view)
      surface.selectedRange = NSRange(location: 0, length: 0)
      view.addSelectionToNextFindMatch(nil)
      XCTAssertNotNil(surface.searchContinuation, "前提: ⌘D 継続中")
      view.setMarkedText(
        "あ", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertTrue(view.hasMarkedText(), "前提: IME 変換中")
      recorder.count = 0
    }

    armContinuationAndComposition()
    XCTAssertTrue(window.makeFirstResponder(other))
    XCTAssertEqual(recorder.count, 0, "resignFirstResponder() で誤発火しない")

    armContinuationAndComposition()
    try sendLeftClick(in: view, window: window, at: CGPoint(x: 20, y: 15))
    XCTAssertEqual(stack.place.primary, .stackText, "前提: 見出しの選べる文が主になっている")
    XCTAssertEqual(recorder.count, 0, "見出しの選べる文クリックで誤発火しない")

    armContinuationAndComposition()
    let zoneTop = surface.topInset + CGFloat(surface.rows.top(ofBlock: 0))
    let fieldPt = CGPoint(x: surface.surfaceLayout.text.minX + 20, y: zoneTop + 12)
    try sendLeftClick(in: view, window: window, at: fieldPt)
    XCTAssertEqual(surface.primary, .field("note"), "前提: 入力欄が主になっている")
    XCTAssertEqual(recorder.count, 0, "ZoneTextField クリックで誤発火しない")

    armContinuationAndComposition()
    let textPt = CGPoint(x: surface.surfaceLayout.text.minX + 20, y: zoneTop + 38)
    try sendLeftClick(in: view, window: window, at: textPt)
    XCTAssertEqual(surface.primary, .zoneText, "前提: 絵の差し込みの選べる文が主になっている")
    XCTAssertEqual(recorder.count, 0, "zoneText クリックで誤発火しない")
  }

  private struct FocusSwitchEnv {
    let opened: Opened
    let stack: MetalSurfaceStack
    let window: NSWindow
    let recorder: BodyInteractRecorder
    let other: NSView
  }

  private func makeFocusSwitchEnv() throws -> FocusSwitchEnv {
    let field = ZoneTextField(
      id: "note",
      style: ZoneTextField.Style(
        font: NSFont.systemFont(ofSize: 12), lineHeight: 16, textColor: .white,
        caretColor: .white, selectionColor: .blue, inactiveSelectionColor: .gray))
    let zone = FieldAndTextZone(field: field, text: "comment body")
    let headerZone = SelectableHeaderZone(height: 30, text: "HeaderTitle")
    let opened = try open("foo bar\nfoo baz\n", name: "a.txt", size: size, placed: false)
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let recorder = BodyInteractRecorder()
    stack.delegate = recorder
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = stack.place.view
    addTeardownBlock { @MainActor in window.contentView = nil }
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: size, scale: 2, space: FrameMaterial.defaultSpace, visible: false)
    opened.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 1, content: .zone(zone))]))
    stack.setSections(
      [
        StackSection(
          id: "s0", header: .init(zone: headerZone, height: 30), body: .surface(opened.surface))
      ], layout: StackLayout())
    stack.keySurface = opened.surface
    stack.flush()
    let other = BodyFocusProbeView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    window.contentView?.addSubview(other)
    return FocusSwitchEnv(
      opened: opened, stack: stack, window: window, recorder: recorder, other: other)
  }

  /// 無視されるべき IME 呼び出し（`discardMarkedText` 同期再入・非変換中の空 `setMarkedText`／`unmarkText`・
  /// 読み取り専用面への `setMarkedText`）では `didInteractWithBodyOf` が発火せず、不要な描画更新も起きないこと。
  func testIgnoredIMEInputDoesNotFireBodyInteractOrCommitTransaction() throws {
    let opened = try open("alpha\nbeta\n", name: "a.txt", size: size)
    let surface = opened.surface
    let view = surface.placed.view
    _ = host(opened, size: size)
    let recorder = BodyInteractRecorder()
    opened.stack.delegate = recorder
    let context = fakeInputMethod(opened)

    // 1. 非変換中の空 setMarkedText と unmarkText は無視され、通知も取引確定も起きない。
    let revBefore = surface.drawn.revision
    view.setMarkedText(
      "", selectedRange: NSRange(location: 0, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    view.unmarkText()
    XCTAssertEqual(recorder.count, 0, "非変換中の空 setMarkedText / unmarkText で発火しない")
    XCTAssertEqual(surface.drawn.revision, revBefore, "空取引も確定しない")

    // 2. discardMarkedText() の同期再入コールバックでは発火しない。
    view.setMarkedText(
      "あ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    recorder.count = 0
    context.onDiscard = { client in
      client.setMarkedText(
        "い", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    surface.selectedRange = NSRange(location: 0, length: 0)
    XCTAssertEqual(recorder.count, 0, "discardMarkedText() 同期再入の setMarkedText で発火しない")

    // 3. 読み取り専用面への setMarkedText では発火も取引確定も起きない。
    surface.isEditable = false
    surface.flush()
    let roRev = surface.drawn.revision
    recorder.count = 0
    view.setMarkedText(
      "う", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertEqual(recorder.count, 0, "読み取り専用面への setMarkedText で発火しない")
    XCTAssertEqual(surface.drawn.revision, roRev, "読み取り専用面で空取引を確定しない")
  }

  /// 本文テキスト領域の右クリックは選択内・選択外によらず `didInteractWithBodyOf` を発火せず、
  /// 編集 undo/redo・⌘U では発火し、`.foldBand` の右クリックはメニューを出さず焦点・変換・通知を動かさないこと。
  func testBodyRightClickUndoAndFoldBandRightClickSuppression() throws {
    let opened = try open("alpha beta\ngamma\ndelta\nepsilon\n", name: "a.txt", size: size)
    let surface = opened.surface
    let view = surface.placed.view
    let window = host(opened, size: size)
    let hostSide = RecordingHost()
    surface.host = hostSide
    let recorder = BodyInteractRecorder()
    opened.stack.delegate = recorder
    surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false,
        foldBand: FoldBand(
          height: 20, background: .blue, hoverBackground: .red, lineColor: .gray, lineWidth: 1,
          label: nil)),
      rows: SurfaceRows(folds: [1..<3]))

    let lineH = surface.config.lineHeight
    let cell = surface.config.cell
    let row0Y = surface.topInset + lineH * 0.5
    let insideSelPt = CGPoint(x: surface.surfaceLayout.text.minX + cell * 2, y: row0Y)
    let outsideSelPt = CGPoint(x: surface.surfaceLayout.text.minX + cell * 8, y: row0Y)

    // 1. 選択内の本文右クリック: 選択を保ったままメニューを返し、bodyInteracted は発火しない。
    surface.selectedRange = NSRange(location: 0, length: 5)
    recorder.count = 0
    let insideMenu = view.menu(for: try rightClickEvent(in: view, window: window, at: insideSelPt))
    XCTAssertNotNil(insideMenu)
    XCTAssertEqual(surface.selectedRange, NSRange(location: 0, length: 5), "選択内右クリックは選択を保つ")
    XCTAssertEqual(recorder.count, 0, "選択内の本文右クリックでは発火しない")

    // 2. 選択外の本文右クリック: キャレットを動かし、メニューを返し、bodyInteracted は発火しない。
    let outsideMenu = view.menu(
      for: try rightClickEvent(in: view, window: window, at: outsideSelPt))
    XCTAssertNotNil(outsideMenu)
    XCTAssertEqual(surface.selectedRange.length, 0)
    XCTAssertEqual(recorder.count, 0, "選択外の本文右クリックでは発火しない")

    // 3. ⌘U・undo・redo で発火。
    view.cursorUndo(nil)
    XCTAssertEqual(recorder.count, 1, "⌘U で発火")
    view.insertText("Z", replacementRange: NSRange(location: NSNotFound, length: 0))
    recorder.count = 0
    view.undo(nil)
    XCTAssertEqual(recorder.count, 1, "undo で発火")
    view.redo(nil)
    XCTAssertEqual(recorder.count, 2, "redo で発火")

    // 4. .foldBand の右クリック: メニュー nil・変換非確定・焦点非奪取・bodyInteracted 非発火。
    let foldPt = CGPoint(
      x: surface.surfaceLayout.text.minX + 20,
      y: surface.topInset + CGFloat(surface.rows.top(ofBand: 0)) + 10)
    // 4a. 変換中のまま右クリックしても変換が確定されず通知も出ない。
    XCTAssertTrue(window.makeFirstResponder(view))
    view.setMarkedText(
      "あ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(view.hasMarkedText(), "前提: IME 変換中")
    recorder.count = 0
    XCTAssertNil(
      view.menu(for: try rightClickEvent(in: view, window: window, at: foldPt)),
      ".foldBand の右クリックはメニューを出さない")
    XCTAssertTrue(view.hasMarkedText(), ".foldBand の右クリックは変換を確定しない")
    XCTAssertEqual(recorder.count, 0, ".foldBand の右クリックで bodyInteracted は発火しない")

    // 4b. 他 view が焦点を持つ状態で右クリックしても焦点を奪わない。
    let other = BodyFocusProbeView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    window.contentView?.addSubview(other)
    XCTAssertTrue(window.makeFirstResponder(other))
    recorder.count = 0
    XCTAssertNil(view.menu(for: try rightClickEvent(in: view, window: window, at: foldPt)))
    XCTAssertTrue(window.firstResponder === other, ".foldBand の右クリックは焦点を奪わない")
    XCTAssertEqual(recorder.count, 0)
  }

  /// IME 変換中（`isComposing`）に `undo`・`copy`・空ペーストボードの `paste`・履歴空の `cursorUndo`・
  /// `writeSelection` を呼んだとき、いずれも変換を終えて `didInteractWithBodyOf` を発火すること。
  func testComposingUndoCopyPasteCursorUndoAndWriteSelectionFireBodyInteract() throws {
    let opened = try open("alpha\nbeta\n", name: "a.txt", size: size)
    let surface = opened.surface
    let view = surface.placed.view
    _ = host(opened, size: size)
    let board = privatePasteboard(opened)
    let recorder = BodyInteractRecorder()
    opened.stack.delegate = recorder

    func beginComposition() {
      view.setMarkedText(
        "あ", selectedRange: NSRange(location: 1, length: 0),
        replacementRange: NSRange(location: NSNotFound, length: 0))
      XCTAssertTrue(view.hasMarkedText(), "前提: IME 変換中")
      recorder.count = 0
    }

    beginComposition()
    view.undo(nil)
    XCTAssertFalse(view.hasMarkedText())
    XCTAssertEqual(recorder.count, 1, "変換中の undo で発火")

    beginComposition()
    view.copy(nil)
    XCTAssertFalse(view.hasMarkedText())
    XCTAssertEqual(recorder.count, 1, "変換中の copy で発火")

    board.clearContents()
    beginComposition()
    view.paste(nil)
    XCTAssertFalse(view.hasMarkedText())
    XCTAssertEqual(recorder.count, 1, "変換中の空ペーストボード paste で発火")

    // 本文変更により cursorHistory は空の状態。
    beginComposition()
    view.cursorUndo(nil)
    XCTAssertFalse(view.hasMarkedText())
    XCTAssertEqual(recorder.count, 1, "変換中の履歴空 cursorUndo で発火")

    beginComposition()
    _ = view.writeSelection(to: board, types: [.string])
    XCTAssertFalse(view.hasMarkedText())
    XCTAssertEqual(recorder.count, 1, "変換中の writeSelection で発火")
  }

  private func sendLeftClick(in view: NSView, window: NSWindow, at pt: CGPoint) throws {
    let loc = view.convert(pt, to: nil)
    let down = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: loc, modifierFlags: [], timestamp: CACurrentMediaTime(),
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
      ))
    let up = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseUp, location: loc, modifierFlags: [], timestamp: CACurrentMediaTime(),
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0
      ))
    view.mouseDown(with: down)
    view.mouseUp(with: up)
  }

  private func rightClickEvent(in view: NSView, window: NSWindow, at pt: CGPoint) throws -> NSEvent
  {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: view.convert(pt, to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1))
  }
}

private final class BodyFocusProbeView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

@MainActor
private final class SelectableHeaderZone: SurfaceZone {
  let height: CGFloat
  let text: String

  init(height: CGFloat, text: String) {
    self.height = height
    self.text = text
  }

  func picture(width: CGFloat) -> ZonePicture {
    let styled = ZoneStyledText([
      (text, ZoneTextStyle(font: NSFont.systemFont(ofSize: 12), color: .white))
    ])
    return ZonePicture.single(
      height: height,
      elements: [
        .box(ZoneBox(frame: CGRect(x: 0, y: 0, width: width, height: height), fill: .darkGray))
      ],
      texts: [ZoneText.laid("hdr-text", styled, width: width, origin: CGPoint(x: 8, y: 18))])
  }

  func zone(_ event: ZoneEvent) {}
}

@MainActor
private final class FieldAndTextZone: SurfaceZone {
  let field: ZoneTextField
  let text: String

  init(field: ZoneTextField, text: String) {
    self.field = field
    self.text = text
  }

  func picture(width: CGFloat) -> ZonePicture {
    let styled = ZoneStyledText([
      (text, ZoneTextStyle(font: NSFont.systemFont(ofSize: 12), color: .white))
    ])
    return ZonePicture.single(
      height: 56,
      elements: [
        .field(
          ZoneField(frame: CGRect(x: 4, y: 4, width: max(40, width - 8), height: 20), field: field))
      ],
      texts: [
        ZoneText.laid("zone-text", styled, width: max(40, width - 8), origin: CGPoint(x: 8, y: 42))
      ])
  }

  func zone(_ event: ZoneEvent) {}
}
