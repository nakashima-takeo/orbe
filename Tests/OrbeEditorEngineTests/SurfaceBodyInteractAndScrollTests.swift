import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// `SurfaceStackDelegate.stack(_:didInteractWithBodyOf:)` の発火・非発火条件と、
/// `SurfaceStack.adjustScroll(by:)` の同一取引フレーム変更＋相対スクロール補正・上下端クランプを確かめる。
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

  /// `SurfaceStack.adjustScroll(by:)`——同一取引での `frame` 変更＋相対スクロール補正・横位置維持・
  /// 上端（0）と下端（`limits.maximum.y`）クランプ・非面スタック下端での拡大時に二重減算しないことを確かめる。
  func testAdjustScrollClampsAndComposesWithSameTransactionFrameResize() throws {
    // 1. 面スタック: 同一取引で frame 縮小（400 -> 368）+ adjustScroll(by: +32) と横位置保持・上下端クランプ。
    let text =
      (0..<120).map { "line \($0) " + String(repeating: "x", count: 80) }
      .joined(separator: "\n") + "\n"
    let opened = try open(text, name: "a.txt", size: CGSize(width: 300, height: 400), wraps: false)
    let stack = opened.stack
    // 1 コマ描いて描画スレッドに最も長い行の幅を測らせ、横スクロール範囲を確定させる。
    _ = try stack.pixelShot()
    stack.scroll(toX: 80)
    stack.adjustScroll(by: 120)
    stack.flush()
    XCTAssertEqual(stack.shownPosition.x, 80, accuracy: 0.001, "横スクロール位置を保持")
    XCTAssertEqual(stack.shownPosition.y, 120, accuracy: 0.001)

    // 同一取引で高さ縮小 400 -> 368 と +32 補正を合わせて 1 回の flush に載せる。
    stack.viewStateDidChange(
      size: CGSize(width: 300, height: 368), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.adjustScroll(by: 32)
    stack.flush()
    XCTAssertEqual(stack.shownPosition.y, 152, accuracy: 0.001, "同一取引で +32 反映")
    XCTAssertEqual(stack.shownPosition.x, 80, accuracy: 0.001, "横スクロール位置を維持")

    // 上端クランプ（0 未満にならない）
    stack.adjustScroll(by: -500)
    stack.flush()
    XCTAssertEqual(stack.shownPosition.y, 0, accuracy: 0.001, "上端 0 にクランプ")

    // 下端クランプ（limits.lastTop を超えない）
    let maxY = max(0, stack.limits().lastTop)
    stack.adjustScroll(by: 100_000)
    stack.flush()
    XCTAssertEqual(stack.shownPosition.y, maxY, accuracy: 0.001, "下端 limits.maximum.y にクランプ")

    // 2. 非面（space）スタック: 下端到達中に frame 拡大（368 -> 400）+ adjustScroll(by: -32) でも二重減算しない。
    let spaceStack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    spaceStack.view.appearance = NSAppearance(named: .darkAqua)
    spaceStack.viewStateDidChange(
      size: CGSize(width: 300, height: 368), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    spaceStack.setSections(
      [StackSection(id: "body", body: .space(estimatedHeight: 1000))], layout: StackLayout())
    spaceStack.adjustScroll(by: 632)
    spaceStack.flush()
    XCTAssertEqual(spaceStack.shownPosition.y, 632, accuracy: 0.001, "前提: 下端 (1000 - 368 = 632)")

    spaceStack.viewStateDidChange(
      size: CGSize(width: 300, height: 400), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    spaceStack.adjustScroll(by: -32)
    spaceStack.flush()
    XCTAssertEqual(
      spaceStack.shownPosition.y, 600, accuracy: 0.001,
      "frame 拡大と同時に -32 しても先にクランプされて二重減算（568）にならない")
  }
}

@MainActor
private final class BodyInteractRecorder: SurfaceStackDelegate {
  var count = 0

  func stackDidChangeSections(_ stack: any SurfaceStack) {}
  func stackDidChangeKeySurface(_ stack: any SurfaceStack) {}
  func stackDidReceiveUserInput(_ stack: any SurfaceStack) {}
  func stack(_ stack: any SurfaceStack, didDragDividerToLeft width: CGFloat) {}
  func stackDidDoubleClickDivider(_ stack: any SurfaceStack) {}

  func stack(_ stack: any SurfaceStack, didInteractWithBodyOf surface: any TextSurface) {
    count += 1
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
