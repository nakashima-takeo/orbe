import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 操作ガター（`ActionGutter`）の単一面・並列中央 52pt の描画層順・折り返し 1 段目配置・2 スロット固定幾何・
/// ホバーと押下の契約を確かめる。
///
/// 壊れると何が起きるか。行背景や overlay が操作ガターへ滲む、畳み帯や飾り帯を罫線が貫通する、
/// 折り返し行の 2 段目にボタンが重複したり塗りが途切れたりする、ガター押下でフォーカスや本文選択が奪われる。
@MainActor
final class SurfaceActionGutterTests: EngineTestCase {
  let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
  let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
  let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
  let yellow = NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)
  let cyan = NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1)
  let magenta = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
  let purple = NSColor(srgbRed: 0.6, green: 0, blue: 0.8, alpha: 1)
  let darkGray = NSColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1)
  let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

  func solidImage(size side: CGFloat, color: NSColor) -> NSImage {
    NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
      color.setFill()
      rect.fill()
      return true
    }
  }

  func makeGutter() -> ActionGutter {
    ActionGutter(
      width: 52, lineColor: yellow,
      fills: [
        ActionGutter.Fill(background: blue, lineColor: cyan),
        ActionGutter.Fill(background: purple, lineColor: magenta),
      ],
      buttonSize: CGSize(width: 20, height: 18), buttonGap: 4, buttonRadius: 0,
      iconSize: CGSize(width: 10, height: 10),
      buttons: [
        ActionGutter.ButtonStyle(
          background: red, border: nil, icon: solidImage(size: 10, color: white),
          hoverBackground: green, hoverBorder: nil,
          hoverIcon: solidImage(size: 10, color: yellow)),
        ActionGutter.ButtonStyle(
          background: magenta, border: nil, icon: solidImage(size: 10, color: cyan),
          hoverBackground: yellow, hoverBorder: nil,
          hoverIcon: solidImage(size: 10, color: red)),
      ])
  }

  /// 単一面の描画層順——underlay・leadingBar は x=0 から、通常行地・overlay は x=gutter.action から、
  /// ガター塗りと右 1px 線は 0..<52（左辺線なし）、RowBand/FoldBand は罫線を貫通させず覆い、
  /// leading/trailing ボタンは 4..<24・28..<48 の固定幾何（leading==nil でも trailing は 28..<48）で描かれる。
  func testSingleSurfaceActionGutterLayerOrderAndFixedSlotGeometry() throws {
    let size = CGSize(width: 380, height: 260)
    let opened = try open("line0\nline1\nline2\nline3\nline4\nline5\n", name: "a.txt", size: size)
    let surface = opened.surface
    let lineH = surface.config.lineHeight
    surface.setPresentation(
      makeLayerOrderPresentation(),
      rows: SurfaceRows(
        insertions: [RowInsertion(line: 2, content: .rowBand(0))],
        spans: [
          LineSpan(
            line: 0, style: 0, override: 0,
            gutterButtons: GutterButtons(leading: nil, trailing: GutterButton(id: 10, style: 1))),
          LineSpan(
            line: 1, style: 1, gutterFill: 0,
            gutterButtons: GutterButtons(
              leading: GutterButton(id: 11, style: 0), trailing: GutterButton(id: 12, style: 1))),
          LineSpan(line: 2),
        ],
        folds: [3..<5]))

    let shot = try pixelShot(opened)
    let row0Mid = surface.topInset + lineH * 0.5
    let row1Mid = surface.topInset + lineH * 1.5
    let bandMid = surface.topInset + CGFloat(surface.rows.top(ofBlock: 0)) + 11
    let foldMid = surface.topInset + CGFloat(surface.rows.top(ofBand: 0)) + 11

    XCTAssertEqual(shot.rgb(1, row0Mid), [255, 255, 255], "leadingBar は x=0 から描かれる")
    XCTAssertEqual(shot.rgb(10, row0Mid), [51, 51, 51], "underlay は x=0 から・行地と overlay はガターへ滲まない")
    XCTAssertEqual(shot.rgb(30, row0Mid), [255, 0, 255], "leading==nil でも trailing は 28..<48")
    let trailingIcon = shot.rgb(38, row0Mid)
    XCTAssertTrue(trailingIcon[0] <= 2 && trailingIcon[1] >= 253 && trailingIcon[2] >= 253)
    XCTAssertEqual(shot.rgb(51.5, row0Mid), [255, 255, 0], "通常行の右 1px 罫線（黄）")
    let body0 = shot.rgb(200, row0Mid)
    XCTAssertTrue(body0[0] < 10 && body0[1] > 100 && body0[2] > 100, "overlay は操作ガター右端から重なる")

    XCTAssertEqual(shot.rgb(1, row1Mid), [0, 0, 255], "単一面は左辺線なし・ガター塗り青")
    XCTAssertEqual(shot.rgb(6, row1Mid), [255, 0, 0], "leading ボタン背景（赤）は 4..<24")
    XCTAssertEqual(shot.rgb(14, row1Mid), [255, 255, 255], "leading アイコン（白）は中央")
    XCTAssertEqual(shot.rgb(26, row1Mid), [0, 0, 255], "ボタン間 4pt gap（24..<28）はガター塗り青")
    XCTAssertEqual(shot.rgb(51.5, row1Mid), [0, 255, 255], "ガター塗り行の右 1px 線は fill.lineColor")

    XCTAssertEqual(shot.rgb(51.5, bandMid), shot.rgb(120, bandMid), "RowBand 区間で右罫線が透過しない")
    XCTAssertEqual(shot.rgb(51.5, foldMid), shot.rgb(120, foldMid), "FoldBand 区間で右罫線が透過しない")
  }

  private func makeLayerOrderPresentation() -> SurfacePresentation {
    SurfacePresentation(
      showsMinimap: false, numberColumns: 1, showsMarks: false,
      lineStyles: [
        LineStyle(
          background: .color(green), underlay: darkGray,
          leadingBar: LeadingBar(width: 3, color: white)),
        LineStyle(background: .color(green)),
      ],
      lineOverrides: [LineOverride(overlay: NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 0.5))],
      foldBand: FoldBand(
        height: 22, background: NSColor(srgbRed: 0.4, green: 0, blue: 0, alpha: 0.5),
        hoverBackground: red, lineColor: darkGray, lineWidth: 0, label: nil),
      rowBands: [
        RowBand(height: 22, background: NSColor(srgbRed: 0, green: 0.4, blue: 0, alpha: 0.5))
      ],
      actionGutter: makeGutter())
  }

  /// 折り返し行と折り返し差し込み行: ボタンは 1 段目にのみ描かれて反応し、2 段目はガター塗りと右 1px 線のみ続く。
  func testWrappedRowAndInsertedLinePlaceButtonsOnFirstSegmentAndFillAllSegments() throws {
    let size = CGSize(width: 240, height: 420)
    let long = String(repeating: "abcdef ", count: 6)
    let opened = try open("\(long)\nshort\n", name: "a.txt", size: size, wraps: true)
    _ = host(opened, size: size)
    let old = InsertedText()
    _ = old.lines([String(repeating: "removed ", count: 6)])
    let surface = opened.surface
    let target = ActionGutterRecorder()
    let lineH = surface.config.lineHeight
    let presentation = SurfacePresentation(
      showsMinimap: false, numberColumns: 2, showsMarks: false, actionGutter: makeGutter())
    let rows = SurfaceRows(
      insertions: [
        RowInsertion(
          line: 0,
          content: .lines([
            InsertedLine(
              line: 0, source: 0, gutterFill: 1,
              gutterButtons: GutterButtons(leading: GutterButton(id: 1, style: 0)))
          ]))
      ],
      spans: [
        LineSpan(
          line: 0, gutterFill: 0,
          gutterButtons: GutterButtons(trailing: GutterButton(id: 2, style: 1))),
        LineSpan(line: 1),
      ],
      sources: [old], actionGutterTarget: target)
    surface.setPresentation(presentation, rows: rows)

    XCTAssertGreaterThan(
      surface.rows.height(ofInserted: 0, inBlock: 0), 1, "前提: 差し込み行が折り返している")
    XCTAssertGreaterThan(surface.rows.segments(ofLine: 0), 1, "前提: 文書行 0 が折り返している")

    let shot = try pixelShot(opened)
    let insSeg0Mid = surface.topInset + lineH * 0.5
    let insSeg1Mid = surface.topInset + lineH * 1.5
    let docSeg0Mid = surface.topInset + CGFloat(surface.rows.y(ofLine: 0)) + lineH * 0.5
    let docSeg1Mid = surface.topInset + CGFloat(surface.rows.y(ofLine: 0)) + lineH * 1.5

    // 折り返した差し込み行: 1 段目に leading ボタン、2 段目はボタンなしで紫塗りのみ。
    XCTAssertEqual(shot.rgb(1, insSeg0Mid), [153, 0, 204], "差し込み行 1 段目のガター塗り")
    XCTAssertEqual(shot.rgb(6, insSeg0Mid), [255, 0, 0], "差し込み行 1 段目の leading ボタン")
    XCTAssertEqual(shot.rgb(6, insSeg1Mid), [153, 0, 204], "差し込み行 2 段目にボタンはなく紫塗りが続く")

    // 折り返した文書行 0: 1 段目に trailing ボタン、2 段目はボタンなしで青塗りと右 1px 線のみ。
    XCTAssertEqual(shot.rgb(30, docSeg0Mid), [255, 0, 255], "折り返し行 1 段目の trailing ボタン")
    XCTAssertEqual(shot.rgb(30, docSeg1Mid), [0, 0, 255], "折り返し行 2 段目にはボタンがなくガター塗りが続く")
    XCTAssertEqual(shot.rgb(51.5, docSeg1Mid), [0, 255, 255], "折り返し行 2 段目にも右 1px 線が続く")

    // クリック反応は 1 段目のみ（2 段目では反応しない）。
    for pt in [
      CGPoint(x: 14, y: insSeg0Mid), CGPoint(x: 14, y: insSeg1Mid),
      CGPoint(x: 38, y: docSeg0Mid), CGPoint(x: 38, y: docSeg1Mid),
    ] {
      try mouse(opened, .leftMouseDown, at: pt)
      try mouse(opened, .leftMouseUp, at: pt)
    }
    XCTAssertEqual(target.pressed, [1, 2], "差し込み行・文書行とも 1 段目クリックのみ発火する")
  }

  /// 単一面の操作ガターボタン: ホバーで色・アイコンが変わり、同一ボタン離しのみ通知され、別位置離しでは通知されない。
  /// 焦点を奪わず本文選択も変えない。
  func testSingleSurfaceGutterButtonHoverPressAndFocuslessBehavior() throws {
    let size = CGSize(width: 340, height: 220)
    let opened = try open("alpha\nbeta\ngamma\n", name: "a.txt", size: size)
    let surface = opened.surface
    let view = surface.placed.view
    let window = host(opened, size: size)
    let target = ActionGutterRecorder()
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, actionGutter: makeGutter()),
      rows: SurfaceRows(
        spans: [
          LineSpan(
            line: 0,
            gutterButtons: GutterButtons(
              leading: GutterButton(id: 7, style: 0), trailing: GutterButton(id: 8, style: 1))),
          LineSpan(line: 1),
        ],
        actionGutterTarget: target))
    surface.selectedRange = NSRange(location: 2, length: 0)
    let lineH = surface.config.lineHeight
    let leadingPt = CGPoint(x: 14, y: surface.topInset + lineH * 0.5)
    let trailingPt = CGPoint(x: 38, y: surface.topInset + lineH * 0.5)
    let spacePt = CGPoint(x: 26, y: surface.topInset + lineH * 0.5)

    XCTAssertTrue(view.takesNoFocus(at: leadingPt), "ガターボタンは焦点を奪わない")
    XCTAssertTrue(view.takesNoFocus(at: spacePt), "ガター余白は焦点を奪わない")
    let other = GutterFocusableProbeView(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
    window.contentView?.addSubview(other)
    XCTAssertTrue(window.makeFirstResponder(other))

    // ホバーで hoverBackground（緑）・hoverIcon（黄）へ切り替わる。
    surface.hover(at: leadingPt)
    let hoveredShot = try pixelShot(opened)
    XCTAssertEqual(hoveredShot.rgb(6, leadingPt.y), [0, 255, 0], "ホバー時のボタン背景（緑）")
    XCTAssertEqual(hoveredShot.rgb(14, leadingPt.y), [255, 255, 0], "ホバー時のボタンアイコン（黄）")

    // 押して同じボタン上で離せば 1 回通知し、firstResponder も本文選択も変わらない。
    try mouse(opened, .leftMouseDown, at: leadingPt)
    try mouse(opened, .leftMouseUp, at: leadingPt)
    XCTAssertEqual(target.pressed, [7])
    XCTAssertTrue(window.firstResponder === other, "ガターボタン押下で焦点を奪わない")
    XCTAssertEqual(surface.selectedRange, NSRange(location: 2, length: 0), "本文選択は変わらない")

    // 押して別ボタン上で離せば通知されない。
    try mouse(opened, .leftMouseDown, at: leadingPt)
    try mouse(opened, .leftMouseUp, at: trailingPt)
    XCTAssertEqual(target.pressed, [7], "別位置で離したときは通知しない")

    // host 設定済みでもガターボタン・ガター余白の右クリックはメニューを出さず焦点も奪わず、本文上ではメニューを返す。
    let hostSide = RecordingHost()
    surface.host = hostSide
    for (name, pt) in [("ガターボタン", leadingPt), ("ガター余白", spacePt)] {
      let rightEvent = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: .rightMouseDown, location: view.convert(pt, to: nil), modifierFlags: [],
          timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      XCTAssertNil(view.menu(for: rightEvent), "\(name) の右クリックはメニューを出さない")
      XCTAssertTrue(window.firstResponder === other, "\(name) の右クリックで焦点を奪わない")
    }
    let bodyPt = CGPoint(x: surface.surfaceLayout.text.minX + 12, y: leadingPt.y)
    let bodyRightEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: view.convert(bodyPt, to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    XCTAssertNotNil(view.menu(for: bodyRightEvent), "前提: 本文上の右クリックはメニューを返す")
  }

  /// 並列（`.gutter` 52pt）の操作ガター描画: 左右面の `gutter.action == 0`、中央 52pt に左右 1px 線・塗り・
  /// 固定スロットボタンが描かれ、折り返しで相手側に生じた `blankSegments` を含む全高に塗りが掛かる。
  func testPairedCentralGutterRenderingWithBlankSegments() throws {
    let pairSize = CGSize(width: 180, height: 220)
    let long = String(repeating: "wrapword ", count: 14)
    let left = try open("short\nnext\n", name: "a.txt", size: pairSize, wraps: true, placed: false)
    let right = try open(
      "\(long)\nnext\n", name: "b.txt", size: pairSize, wraps: true, placed: false)
    let gutter = makeGutter()
    let leftPres = SurfacePresentation(
      showsMinimap: false, showsMarks: false, actionGutter: gutter)
    let rightPres = SurfacePresentation(showsMinimap: false, showsMarks: false)
    left.surface.setPresentation(
      leftPres,
      rows: SurfaceRows(
        spans: [
          LineSpan(
            line: 0, gutterFill: 0,
            gutterButtons: GutterButtons(
              leading: GutterButton(id: 21, style: 0), trailing: GutterButton(id: 22, style: 1))),
          LineSpan(line: 1),
        ]))
    right.surface.setPresentation(rightPres, rows: SurfaceRows())

    let setup = makePairStack(
      left: left.surface, right: right.surface, pairSize: pairSize,
      divider: StackLayout.Divider(
        width: 52, color: yellow, hitWidth: 52,
        highlight: StackLayout.DividerHighlight(color: red, width: 1), style: .gutter))
    XCTAssertEqual(left.surface.surfaceLayout.gutter.action, 0, "並列の左面には操作ガター幅を取らない")
    XCTAssertEqual(right.surface.surfaceLayout.gutter.action, 0, "並列の右面には操作ガター幅を取らない")
    XCTAssertGreaterThan(
      left.surface.rows.blankSegments(ofLine: 0), 0, "前提: 左行 0 に blankSegments がある")

    let shot = try setup.stack.pixelShot()
    let lineH = left.surface.config.lineHeight
    let splitLeft = pairSize.width
    let seg0Mid = lineH * 0.5
    let seg1Mid = lineH * 1.5

    // 中央 52pt: 左右両辺に 1px 線（fill.lineColor シアン）、leading(splitLeft+4..<24) と trailing(splitLeft+28..<48)。
    XCTAssertEqual(shot.rgb(splitLeft + 0.5, seg0Mid), [0, 255, 255], "中央ガター左 1px 線")
    XCTAssertEqual(shot.rgb(splitLeft + 51.5, seg0Mid), [0, 255, 255], "中央ガター右 1px 線")
    XCTAssertEqual(shot.rgb(splitLeft + 6, seg0Mid), [255, 0, 0], "中央ガター leading ボタン（赤）")
    XCTAssertEqual(shot.rgb(splitLeft + 30, seg0Mid), [255, 0, 255], "中央ガター trailing ボタン（マゼンタ）")
    // 2 段目（blankSegment）にも青塗りと左右線が続き、ボタンは出ない。
    XCTAssertEqual(shot.rgb(splitLeft + 26, seg1Mid), [0, 0, 255], "blankSegments 全高にガター塗りが掛かる")
    XCTAssertEqual(shot.rgb(splitLeft + 6, seg1Mid), [0, 0, 255], "blankSegments にボタンは出ない")
    XCTAssertEqual(shot.rgb(splitLeft + 0.5, seg1Mid), [0, 255, 255], "blankSegments にも左線が続く")
    withExtendedLifetime(setup.window) {}
  }

  struct PairStackSetup {
    let stack: MetalSurfaceStack
    let window: PointerWindow
    let delegate: PairStackDelegateRecorder
  }

  func makePairStack(
    left: MetalTextSurface, right: MetalTextSurface, pairSize: CGSize,
    divider: StackLayout.Divider, headerHeight: CGFloat = 0
  ) -> PairStackSetup {
    let totalWidth = pairSize.width * 2 + divider.width
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let delegate = PairStackDelegateRecorder()
    stack.delegate = delegate
    let window = PointerWindow(
      contentRect: NSRect(x: 0, y: 0, width: totalWidth, height: pairSize.height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.answersAsKey = true
    window.contentView = stack.place.view
    addTeardownBlock { @MainActor in window.contentView = nil }

    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: totalWidth, height: pairSize.height), scale: 2,
      space: FrameMaterial.defaultSpace, visible: false)
    let header =
      headerHeight > 0
      ? StackSection.Header(
        zone: BoxZone(height: headerHeight, color: darkGray), height: headerHeight) : nil
    stack.setSections(
      [StackSection(id: "pair", header: header, body: .pair(left: left, right: right))],
      layout: StackLayout(leftWidth: pairSize.width, divider: divider))
    stack.keySurface = right
    stack.flush()
    return PairStackSetup(stack: stack, window: window, delegate: delegate)
  }
}

@MainActor
final class ActionGutterRecorder: SurfaceActionGutterTarget {
  var pressed: [Int] = []

  func surface(_ surface: any TextSurface, didPressGutterButton id: Int) {
    pressed.append(id)
  }
}

@MainActor
final class PairStackDelegateRecorder: SurfaceStackDelegate {
  var draggedTo: [CGFloat] = []
  var doubleClicked = 0
  var bodyInteracted: [ObjectIdentifier] = []

  func stackDidChangeSections(_ stack: any SurfaceStack) {}
  func stackDidChangeKeySurface(_ stack: any SurfaceStack) {}
  func stackDidReceiveUserInput(_ stack: any SurfaceStack) {}

  func stack(_ stack: any SurfaceStack, didDragDividerToLeft width: CGFloat) {
    draggedTo.append(width)
  }

  func stackDidDoubleClickDivider(_ stack: any SurfaceStack) {
    doubleClicked += 1
  }

  func stack(_ stack: any SurfaceStack, didInteractWithBodyOf surface: any TextSurface) {
    bodyInteracted.append(ObjectIdentifier(surface))
  }
}

private final class GutterFocusableProbeView: NSView {
  override var acceptsFirstResponder: Bool { true }
}
