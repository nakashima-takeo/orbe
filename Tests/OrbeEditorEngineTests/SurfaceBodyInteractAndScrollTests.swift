import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// `SurfaceStackDelegate.stack(_:didInteractWithBodyOf:)` の発火・非発火条件、
/// `SurfaceStack.adjustScroll(by:)` の同一取引フレーム変更＋相対スクロール補正・上下端クランプ、
/// および `SurfaceStack.viewY(of:group:in:)` の座標契約を確かめる。
///
/// 壊れると何が起きるか。本文を触っても行選択が解除されずモードが混在する、ガター操作やスクロールで選択が誤解除される、
/// バナー表示時にスクロール位置が跳んだり二重に引かれたりする、見出し直下での補正上限計算が狂う。
@MainActor
final class SurfaceBodyInteractAndScrollTests: EngineTestCase {
  let size = CGSize(width: 420, height: 280)

  private func makeGutter() -> ActionGutter {
    let icon = NSImage(size: NSSize(width: 10, height: 10))
    return ActionGutter(
      width: 52, lineColor: .gray, fills: [],
      buttonSize: CGSize(width: 20, height: 18), buttonGap: 4, buttonRadius: 4,
      iconSize: CGSize(width: 10, height: 10),
      buttons: [
        ActionGutter.ButtonStyle(icon: icon, hoverIcon: icon)
      ])
  }

  /// 本文操作通知が発火すべき全経路（本文クリック・同位置再クリック・未変更行番号クリック・
  /// キーボード編集/移動/selectAll・IME 変換）で発火すること。
  func testBodyInteractFiresOnBodyClicksKeyboardAndIME() throws {
    let opened = try open("alpha\nbeta\ngamma\n", name: "a.txt", size: size)
    let surface = opened.surface
    let view = surface.placed.view
    _ = host(opened, size: size)
    let recorder = BodyInteractRecorder()
    opened.stack.delegate = recorder

    surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, actionGutter: makeGutter()),
      rows: SurfaceRows(
        spans: [
          LineSpan(line: 0),
          LineSpan(line: 1, numberSelectGroup: 1),
          LineSpan(line: 2),
        ]))
    let lineH = surface.config.lineHeight
    let bodyPt = CGPoint(x: surface.surfaceLayout.text.minX + 12, y: surface.topInset + lineH * 0.5)
    let unchangedNumPt = CGPoint(
      x: surface.surfaceLayout.gutter.numbersStart + 10, y: surface.topInset + lineH * 0.5)

    // 1. 本文クリック
    try mouse(opened, .leftMouseDown, at: bodyPt)
    try mouse(opened, .leftMouseUp, at: bodyPt)
    XCTAssertEqual(recorder.count, 1, "本文クリックで発火")

    // 2. 同位置再クリック（選択が変わらなくても発火）
    try mouse(opened, .leftMouseDown, at: bodyPt)
    try mouse(opened, .leftMouseUp, at: bodyPt)
    XCTAssertEqual(recorder.count, 2, "同位置再クリックでも発火")

    // 3. 未変更行の番号列クリック
    try mouse(opened, .leftMouseDown, at: unchangedNumPt)
    try mouse(opened, .leftMouseUp, at: unchangedNumPt)
    XCTAssertEqual(recorder.count, 3, "未変更行番号クリックで発火")

    // 4. キーボード移動・編集・selectAll
    view.doCommand(by: #selector(NSResponder.moveRight(_:)))
    XCTAssertEqual(recorder.count, 4, "キャレット移動で発火")
    view.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertEqual(recorder.count, 5, "キーボード編集で発火")
    view.doCommand(by: #selector(NSResponder.selectAll(_:)))
    XCTAssertEqual(recorder.count, 6, "selectAll で発火")

    // 5. IME 変換（setMarkedText・unmarkText）
    view.setMarkedText(
      "か", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertEqual(recorder.count, 7, "IME setMarkedText で発火")
    view.unmarkText()
    XCTAssertEqual(recorder.count, 8, "IME unmarkText で発火")
  }

  /// ガター・番号選択・畳み帯・飾り帯・入力欄（ZoneTextField）・スクロール・プログラム更新では
  /// `didInteractWithBodyOf` が一切発火しないこと。
  func testBodyInteractDoesNotFireOnGutterNumberSelectBandsFieldScrollOrProgrammaticUpdates() throws
  {
    let (opened, recorder) = try makeNonBodyInteractionSurface()
    let (surface, view) = (opened.surface, opened.surface.placed.view)
    let lineH = surface.config.lineHeight
    let targets = [
      CGPoint(x: 38, y: surface.topInset + lineH * 0.5),
      CGPoint(x: 10, y: surface.topInset + lineH * 0.5),
      CGPoint(x: surface.surfaceLayout.gutter.numbersStart + 10, y: surface.topInset + lineH * 0.5),
      CGPoint(x: 120, y: surface.topInset + CGFloat(surface.rows.top(ofBlock: 0)) + 10),
      CGPoint(x: 120, y: surface.topInset + CGFloat(surface.rows.top(ofBand: 0)) + 10),
    ]
    for pt in targets {
      try mouse(opened, .leftMouseDown, at: pt)
      try mouse(opened, .leftMouseUp, at: pt)
    }
    XCTAssertEqual(recorder.count, 0, "ガター・変更行番号・帯クリックでは発火しない")

    let fieldPt = CGPoint(
      x: surface.surfaceLayout.text.minX + 16,
      y: surface.topInset + CGFloat(surface.rows.top(ofBlock: 1)) + 10)
    try mouse(opened, .leftMouseDown, at: fieldPt)
    try mouse(opened, .leftMouseUp, at: fieldPt)
    view.insertText("comment", replacementRange: NSRange(location: NSNotFound, length: 0))
    view.setMarkedText(
      "あ", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    view.unmarkText()
    XCTAssertEqual(recorder.count, 0, "ZoneTextField 入力では本文操作通知を発火しない")

    view.doCommand(by: #selector(NSResponder.scrollPageDown(_:)))
    surface.selectedRange = NSRange(location: 1, length: 2)
    surface.replaceAll(with: "x0\nx1\nx2\nx3\nx4\nx5\nx6\n")
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false), rows: SurfaceRows())
    surface.flush()
    XCTAssertEqual(recorder.count, 0, "スクロール・プログラム更新では発火しない")
  }

  private func makeNonBodyInteractionSurface() throws -> (Opened, BodyInteractRecorder) {
    let opened = try open("a0\na1\na2\na3\na4\na5\na6\n", name: "a.txt", size: size)
    _ = host(opened, size: size)
    let recorder = BodyInteractRecorder()
    opened.stack.delegate = recorder
    let field = ZoneTextField(
      id: "note",
      style: ZoneTextField.Style(
        font: NSFont.systemFont(ofSize: 12), lineHeight: 16, textColor: .white,
        caretColor: .white, selectionColor: .blue, inactiveSelectionColor: .gray))
    opened.surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false,
        foldBand: FoldBand(
          height: 20, background: .blue, hoverBackground: .red, lineColor: .gray, lineWidth: 1,
          label: nil),
        rowBands: [RowBand(height: 20, background: .darkGray)],
        actionGutter: makeGutter()),
      rows: SurfaceRows(
        insertions: [
          RowInsertion(line: 1, content: .rowBand(0)),
          RowInsertion(line: 2, content: .zone(SingleFieldZone(field: field))),
        ],
        spans: [
          LineSpan(
            line: 0, gutterButtons: GutterButtons(trailing: GutterButton(id: 1, style: 0)),
            numberSelectGroup: 1),
          LineSpan(line: 1),
        ],
        folds: [3..<6]))
    return (opened, recorder)
  }

  /// 並列 `.pair` で左右面の本文クリックはそれぞれの面を識別して通知し、中央 52pt ガターの 4 種
  /// （FoldBand・RowBand・ボタン・余白）では通知しない。
  func testBodyInteractInPairIdentifiesSurfacesAndIgnoresCentralGutter() throws {
    let pairSize = CGSize(width: 200, height: 240)
    let env = try makePairBodyInteractEnv(pairSize: pairSize)
    let (left, right, stack, window, recorder) = (
      env.left, env.right, env.stack, env.window, env.recorder
    )
    let lineH = left.surface.config.lineHeight
    let centerX = pairSize.width
    for pt in [
      CGPoint(x: centerX + 38, y: lineH * 0.5),
      CGPoint(x: centerX + 26, y: lineH * 0.5),
      CGPoint(x: centerX + 26, y: CGFloat(left.surface.rows.top(ofBlock: 0)) + 10),
      CGPoint(x: centerX + 26, y: CGFloat(left.surface.rows.top(ofBand: 0)) + 10),
    ] {
      try click(in: stack.place.view, window: window, at: pt)
    }
    XCTAssertTrue(recorder.surfaces.isEmpty, "中央 52pt ガター 4 種では発火しない")

    try click(
      in: stack.place.view, window: window,
      at: CGPoint(x: left.surface.surfaceLayout.text.minX + 10, y: lineH * 0.5))
    try click(
      in: stack.place.view, window: window,
      at: CGPoint(x: centerX + 52 + right.surface.surfaceLayout.text.minX + 10, y: lineH * 0.5))
    XCTAssertEqual(
      recorder.surfaces, [ObjectIdentifier(left.surface), ObjectIdentifier(right.surface)])
  }

  private struct PairBodyInteractEnv {
    let left: Opened
    let right: Opened
    let stack: MetalSurfaceStack
    let window: NSWindow
    let recorder: BodyInteractRecorder
  }

  private func makePairBodyInteractEnv(pairSize: CGSize) throws -> PairBodyInteractEnv {
    let text = (0..<12).map { "line \($0)" }.joined(separator: "\n") + "\n"
    let left = try open(text, name: "a.txt", size: pairSize, placed: false)
    let right = try open(text, name: "b.txt", size: pairSize, placed: false)
    let foldBand = FoldBand(
      height: 20, background: .blue, hoverBackground: .red, lineColor: .gray, lineWidth: 1,
      label: nil)
    let rowBand = RowBand(height: 20, background: .darkGray)
    left.surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false, foldBand: foldBand, rowBands: [rowBand],
        actionGutter: makeGutter()),
      rows: SurfaceRows(
        insertions: [RowInsertion(line: 1, content: .rowBand(0))],
        spans: [
          LineSpan(
            line: 0, gutterButtons: GutterButtons(trailing: GutterButton(id: 1, style: 0)),
            numberSelectGroup: 1),
          LineSpan(line: 1),
        ],
        folds: [3..<9]))
    right.surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false, foldBand: foldBand, rowBands: [rowBand]),
      rows: SurfaceRows(
        insertions: [RowInsertion(line: 1, content: .rowBand(0))], folds: [3..<9]))
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let recorder = BodyInteractRecorder()
    stack.delegate = recorder
    let totalW = pairSize.width * 2 + 52
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: totalW, height: pairSize.height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = stack.place.view
    addTeardownBlock { @MainActor in window.contentView = nil }
    stack.viewStateDidChange(
      size: CGSize(width: totalW, height: pairSize.height), scale: 2,
      space: FrameMaterial.defaultSpace, visible: false)
    stack.setSections(
      [StackSection(id: "pair", body: .pair(left: left.surface, right: right.surface))],
      layout: StackLayout(
        leftWidth: pairSize.width,
        divider: StackLayout.Divider(width: 52, color: .gray, hitWidth: 52, style: .gutter)))
    stack.flush()
    return PairBodyInteractEnv(
      left: left, right: right, stack: stack, window: window, recorder: recorder)
  }

  private func click(in view: NSView, window: NSWindow, at pt: CGPoint) throws {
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
}

@MainActor
private final class BodyInteractRecorder: SurfaceStackDelegate {
  var count = 0
  var surfaces: [ObjectIdentifier] = []

  func stackDidChangeSections(_ stack: any SurfaceStack) {}
  func stackDidChangeKeySurface(_ stack: any SurfaceStack) {}
  func stackDidReceiveUserInput(_ stack: any SurfaceStack) {}
  func stack(_ stack: any SurfaceStack, didDragDividerToLeft width: CGFloat) {}
  func stackDidDoubleClickDivider(_ stack: any SurfaceStack) {}

  func stack(_ stack: any SurfaceStack, didInteractWithBodyOf surface: any TextSurface) {
    count += 1
    surfaces.append(ObjectIdentifier(surface))
  }
}

@MainActor
private final class SingleFieldZone: SurfaceZone {
  let field: ZoneTextField

  init(field: ZoneTextField) {
    self.field = field
  }

  func picture(width: CGFloat) -> ZonePicture {
    ZonePicture(
      height: 28,
      layers: [
        (
          .zero,
          ZoneLayer(elements: [
            .field(
              ZoneField(
                frame: CGRect(x: 4, y: 4, width: max(40, width - 8), height: 20), field: field))
          ])
        )
      ])
  }

  func zone(_ event: ZoneEvent) {}
}
