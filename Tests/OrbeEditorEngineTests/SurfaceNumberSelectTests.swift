import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 変更行の行番号選択口（`SurfaceNumberSelectTarget`）——変更行のみの反応と未変更行のテキスト行選択フォールバック、
/// フォーカス非奪取、クリック・⇧ 拡張・ドラッグプレビュー（選択／解除）と確定、組境界での停止、
/// および `numberSelectHover`・`override.numberBackground`・`numberColor`・`overlay` の描画を確かめる。
///
/// 壊れると何が起きるか。未変更行の行番号クリックでテキスト行選択ができなくなる、変更行選択でフォーカスや本文選択が
/// 奪われる、別区分の行までドラッグで巻き込まれる、選択行の重ね塗りや行番号強調が見えない・操作ガターへ滲む。
@MainActor
final class SurfaceNumberSelectTests: EngineTestCase {
  let size = CGSize(width: 420, height: 260)
  let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
  let yellow = NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)
  let cyan = NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1)

  func makePresentation() -> SurfacePresentation {
    SurfacePresentation(
      showsMinimap: false, numberColumns: 2, showsMarks: false,
      lineStyles: [
        LineStyle(background: .color(NSColor(srgbRed: 0, green: 0.3, blue: 0, alpha: 1)))
      ],
      lineOverrides: [
        LineOverride(
          overlay: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 0.5),
          numberBackground: blue, numberColor: yellow)
      ],
      numberSelectHover: cyan, numberSelectDragOverride: 0)
  }

  /// 変更行（文書行・差し込み行・`showsNumber == false` 重複行）のみ `.numberSelect` に当たり焦点を奪わず、
  /// 未変更行とパッド行は従来のテキスト選択（または非選択）へ落ちる。
  func testChangedRowsReactWithoutFocusStealWhileUnchangedRowsFallThrough() throws {
    let env = try makeMixedNumberSelectSurface()
    let (opened, window, recorder) = (env.opened, env.window, env.recorder)
    let (surface, view) = (opened.surface, opened.surface.placed.view)
    let lineH = surface.config.lineHeight
    let numX = surface.surfaceLayout.gutter.numbersStart + 10
    let ctx0Pt = CGPoint(
      x: numX, y: surface.topInset + CGFloat(surface.rows.y(ofLine: 0)) + lineH * 0.5)
    let ins0Pt = CGPoint(
      x: numX, y: surface.topInset + CGFloat(surface.rows.top(ofBlock: 0)) + lineH * 0.5)
    let overlapPt = CGPoint(
      x: numX, y: surface.topInset + CGFloat(surface.rows.top(ofBlock: 0)) + lineH * 1.5)
    let padPt = CGPoint(
      x: numX, y: surface.topInset + CGFloat(surface.rows.top(ofBlock: 0)) + lineH * 2.5)
    let doc1Pt = CGPoint(
      x: numX, y: surface.topInset + CGFloat(surface.rows.y(ofLine: 1)) + lineH * 0.5)

    for (name, pt) in [("差し込み行", ins0Pt), ("重複行", overlapPt), ("変更文書行", doc1Pt)] {
      guard case .numberSelect = surface.target(at: pt) else {
        return XCTFail("\(name) は .numberSelect に当たること")
      }
      XCTAssertTrue(view.takesNoFocus(at: pt), "\(name) は焦点を奪わない")
    }
    guard case .body = surface.target(at: ctx0Pt), case .body = surface.target(at: padPt) else {
      return XCTFail("未変更行とパッド行の番号列は .body へ落ちること")
    }
    XCTAssertFalse(view.takesNoFocus(at: ctx0Pt))

    let other = FocusableProbeView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    window.contentView?.addSubview(other)
    XCTAssertTrue(window.makeFirstResponder(other))
    surface.selectedRange = NSRange(location: 2, length: 0)

    try mouse(opened, .leftMouseDown, at: overlapPt)
    try mouse(opened, .leftMouseUp, at: overlapPt)
    XCTAssertEqual(recorder.events, [.toggle(.inserted(source: 0, line: 1), group: 1)])
    XCTAssertTrue(window.firstResponder === other, "変更行番号クリックで焦点を奪わない")
    XCTAssertEqual(surface.selectedRange, NSRange(location: 2, length: 0), "本文選択は変わらない")

    try mouse(opened, .leftMouseDown, at: ctx0Pt)
    try mouse(opened, .leftMouseUp, at: ctx0Pt)
    XCTAssertEqual(surface.selectedRange, NSRange(location: 0, length: 5), "未変更行は行全体を選択")
    XCTAssertEqual(recorder.events.count, 1, "未変更行クリックで numberSelectTarget は呼ばれない")
  }

  /// 番号で選べる行番号の上は、重なった別の view が押下を受ける。そこでの ⌃クリックにも本文のメニューが出て、AppKit が足す
  /// AutoFill の項目は、開く直前に除かれる。
  func testControlClickOnASelectableNumberOpensTheBodyMenuWithoutAutoFill() throws {
    let env = try makeMixedNumberSelectSurface()
    let surface = env.opened.surface
    let view = surface.placed.view
    let host = RecordingHost()
    surface.host = host
    let point = CGPoint(
      x: surface.surfaceLayout.gutter.numbersStart + 10,
      y: surface.topInset + CGFloat(surface.rows.y(ofLine: 1)) + surface.config.lineHeight * 0.5)
    let location = view.convert(point, to: nil)
    let hit = try XCTUnwrap(env.window.contentView?.hitTest(location))
    XCTAssertFalse(hit === view, "前提: 当たるのは重なった view")
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: location, modifierFlags: .control, timestamp: 0,
        windowNumber: env.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
        pressure: 1))
    let menu = try XCTUnwrap(hit.menu(for: event), "メニューが出る")
    menu.addItem(withTitle: "AutoFill", action: nil, keyEquivalent: "").identifier =
      NSUserInterfaceItemIdentifier("_NSAutoFill")
    hit.willOpenMenu(menu, with: event)
    XCTAssertEqual(menu.items.map(\.title), ["Copy"])
  }

  private struct MixedNumberSelectEnv {
    let opened: Opened
    let window: NSWindow
    let recorder: NumberSelectRecorder
  }

  private func makeMixedNumberSelectSurface() throws -> MixedNumberSelectEnv {
    let opened = try open("ctx0\nchg1\nchg2\nctx3\n", name: "a.txt", size: size)
    let old = InsertedText()
    _ = old.lines(["del0", "overlap1"])
    let window = host(opened, size: size)
    let recorder = NumberSelectRecorder()
    opened.surface.setPresentation(
      makePresentation(),
      rows: SurfaceRows(
        insertions: [
          RowInsertion(
            line: 1,
            content: .lines([
              InsertedLine(line: 0, source: 0, numberSelectGroup: 1),
              InsertedLine(line: 1, source: 0, showsNumber: false, numberSelectGroup: 1),
              InsertedLine(style: nil),
            ]))
        ],
        spans: [
          LineSpan(line: 0),
          LineSpan(line: 1, style: 0, numberSelectGroup: 1),
          LineSpan(line: 3),
        ],
        sources: [old], numberSelectTarget: recorder))
    return MixedNumberSelectEnv(opened: opened, window: window, recorder: recorder)
  }

  /// ⇧ クリックの `.extend`、非選択行からの選択ドラッグプレビュー＋確定、既選択行からの解除ドラッグプレビュー＋確定、
  /// および別グループ境界でのドラッグ停止を検証する。
  func testShiftExtendDragPreviewSelectDeselectAndGroupBoundaryStop() throws {
    let opened = try open("a0\na1\na2\nb3\nb4\n", name: "a.txt", size: size)
    let surface = opened.surface
    _ = host(opened, size: size)
    let recorder = NumberSelectRecorder()
    surface.setPresentation(
      makePresentation(),
      rows: SurfaceRows(
        spans: [
          LineSpan(line: 0, style: 0, numberSelectGroup: 1),
          LineSpan(line: 3, style: 0, numberSelectGroup: 2),
        ],
        numberSelectTarget: recorder))
    let lineH = surface.config.lineHeight
    let numX = surface.surfaceLayout.gutter.numbersStart + 10
    let rowPt = { (row: Int) in
      CGPoint(x: numX, y: surface.topInset + CGFloat(surface.rows.y(ofLine: row)) + lineH * 0.5)
    }

    // 1. ⇧ クリックは .extend を 1 回だけ通知し、ドラッグプレビューを残さない。
    try mouse(opened, .leftMouseDown, at: rowPt(2), flags: .shift)
    try mouse(opened, .leftMouseUp, at: rowPt(2), flags: .shift)
    XCTAssertEqual(recorder.events, [.extend(to: .document(2), group: 1)])
    XCTAssertNil(surface.drawn.numberSelectDrag)

    try mouse(opened, .leftMouseDown, at: rowPt(0))
    XCTAssertEqual(
      surface.drawn.numberSelectDrag,
      NumberSelectDragMaterial(first: .document(0), last: .document(0), group: 1, selecting: true))
    try mouse(opened, .leftMouseDragged, at: rowPt(4))
    XCTAssertEqual(
      surface.drawn.numberSelectDrag,
      NumberSelectDragMaterial(first: .document(0), last: .document(2), group: 1, selecting: true),
      "別グループ 2 の手前の行 2 でドラッグが止まる")
    XCTAssertEqual(try pixelShot(opened).rgb(numX, rowPt(1).y), [0, 0, 255], "選択プレビューの番号背景")

    try mouse(opened, .leftMouseUp, at: rowPt(4))
    XCTAssertNil(surface.drawn.numberSelectDrag, "mouseUp 後にプレビューは消える")
    XCTAssertEqual(
      recorder.events.last,
      .drag(from: .document(0), to: .document(2), group: 1, selecting: true))

    recorder.selected = [.document(0), .document(1), .document(2)]
    surface.setPresentation(
      makePresentation(),
      rows: SurfaceRows(
        spans: [
          LineSpan(line: 0, style: 0, override: 0, numberSelectGroup: 1),
          LineSpan(line: 3, style: 0, numberSelectGroup: 2),
        ],
        numberSelectTarget: recorder))
    try mouse(opened, .leftMouseDown, at: rowPt(2))
    try mouse(opened, .leftMouseDragged, at: rowPt(0))
    XCTAssertEqual(
      surface.drawn.numberSelectDrag,
      NumberSelectDragMaterial(first: .document(0), last: .document(2), group: 1, selecting: false)
    )
    XCTAssertNotEqual(
      try pixelShot(opened).rgb(numX, rowPt(1).y), [0, 0, 255], "解除プレビュー中は青背景が外れる")
    try mouse(opened, .leftMouseUp, at: rowPt(0))
    XCTAssertEqual(
      recorder.events.last,
      .drag(from: .document(0), to: .document(2), group: 1, selecting: false))
  }

  /// ホバー背景（`numberSelectHover`）と選択上書き（`numberBackground`・`numberColor`・`overlay`）の描画を検証する。
  func testNumberSelectHoverAndSelectedOverrideRendering() throws {
    let opened = try open("a0\na1\na2\n", name: "a.txt", size: size)
    let surface = opened.surface
    surface.setPresentation(
      makePresentation(),
      rows: SurfaceRows(
        spans: [
          LineSpan(line: 0, style: 0, numberSelectGroup: 1),
          LineSpan(line: 1, style: 0, override: 0, numberSelectGroup: 1),
          LineSpan(line: 2),
        ]))
    let lineH = surface.config.lineHeight
    let numX = surface.surfaceLayout.gutter.numbersStart + 6
    let row0Y = surface.topInset + lineH * 0.5
    let row1Y = surface.topInset + lineH * 1.5

    surface.hover(at: CGPoint(x: numX, y: row0Y))
    XCTAssertEqual(surface.drawn.numberSelectHover, .document(0))

    let shot = try pixelShot(opened)
    XCTAssertEqual(shot.rgb(numX, row0Y), [0, 255, 255], "ホバーした変更行の番号列が numberSelectHover（シアン）")
    XCTAssertEqual(shot.rgb(numX, row1Y), [0, 0, 255], "選択済み行の番号列が numberBackground（青）")
    // 選択済み行の本文側に override.overlay（半透明青）が行地（暗緑）へ合成されている。
    let bodyX = surface.surfaceLayout.text.minX + 60
    let normalBody = shot.rgb(bodyX, row0Y)
    let selectedBody = shot.rgb(bodyX, row1Y)
    XCTAssertGreaterThan(selectedBody[2], normalBody[2] + 80, "選択済み行の本文に override.overlay が重なる")
    // 選択済み行の番号文字に黄（numberColor）のインクが出ている。
    let numEnd = surface.surfaceLayout.gutter.width - surface.surfaceLayout.gutter.numbersInset
    let hasYellowDigit = stride(
      from: surface.topInset + lineH, to: surface.topInset + lineH * 2, by: 1
    )
    .contains { y in
      stride(from: surface.surfaceLayout.gutter.numbersStart, to: numEnd, by: 1).contains { x in
        let rgb = shot.rgb(x, y)
        return rgb[0] > 150 && rgb[1] > 150 && rgb[2] < 120
      }
    }
    XCTAssertTrue(hasYellowDigit, "選択済み行の行番号文字が override.numberColor（黄）で描かれる")
  }

  /// 差し込み行を含む同グループ内のドラッグが未変更行を跨いで連続選択でき、ドラッグ中の `setPresentation` 差し替えで
  /// ドラッグが安全にキャンセルされ確定通知が飛ばないことを検証する。
  func testInsertedLineDragAcrossUnchangedAndCancelOnRowReplacement() throws {
    let opened = try open("a0\nctx1\na2\n", name: "a.txt", size: size)
    let surface = opened.surface
    _ = host(opened, size: size)
    let old = InsertedText()
    _ = old.lines(["del0"])
    let recorder = NumberSelectRecorder()
    let rows = SurfaceRows(
      insertions: [
        RowInsertion(
          line: 0, content: .lines([InsertedLine(line: 0, source: 0, numberSelectGroup: 1)]))
      ],
      spans: [
        LineSpan(line: 0, style: 0, numberSelectGroup: 1),
        LineSpan(line: 1),
        LineSpan(line: 2, style: 0, numberSelectGroup: 1),
      ],
      sources: [old], numberSelectTarget: recorder)
    surface.setPresentation(makePresentation(), rows: rows)

    let lineH = surface.config.lineHeight
    let numX = surface.surfaceLayout.gutter.numbersStart + 10
    let insPt = CGPoint(
      x: numX, y: surface.topInset + CGFloat(surface.rows.top(ofBlock: 0)) + lineH * 0.5)
    let doc2Pt = CGPoint(
      x: numX, y: surface.topInset + CGFloat(surface.rows.y(ofLine: 2)) + lineH * 0.5)

    // 差し込み行から未変更行 1 を跨いで文書行 2 までドラッグ → 1 本の .drag として確定
    try mouse(opened, .leftMouseDown, at: insPt)
    try mouse(opened, .leftMouseDragged, at: doc2Pt)
    try mouse(opened, .leftMouseUp, at: doc2Pt)
    XCTAssertEqual(
      recorder.events,
      [.drag(from: .inserted(source: 0, line: 0), to: .document(2), group: 1, selecting: true)])

    // ドラッグ途中に並びが差し替わるとキャンセルされ、mouseUp でも発火しない
    try mouse(opened, .leftMouseDown, at: insPt)
    try mouse(opened, .leftMouseDragged, at: doc2Pt)
    surface.setPresentation(makePresentation(), rows: SurfaceRows(numberSelectTarget: recorder))
    try mouse(opened, .leftMouseUp, at: doc2Pt)
    XCTAssertEqual(recorder.events.count, 1, "並び差し替えでドラッグキャンセルされ確定イベントは増えない")
  }
}

@MainActor
final class NumberSelectRecorder: SurfaceNumberSelectTarget {
  var selected: Set<NumberSelectRow> = []
  var events: [NumberSelectEvent] = []

  func surface(_ surface: any TextSurface, isNumberRowSelected row: NumberSelectRow, group: Int)
    -> Bool
  {
    selected.contains(row)
  }

  func surface(_ surface: any TextSurface, didSelectNumbers event: NumberSelectEvent) {
    events.append(event)
  }
}

private final class FocusableProbeView: NSView {
  override var acceptsFirstResponder: Bool { true }
}
