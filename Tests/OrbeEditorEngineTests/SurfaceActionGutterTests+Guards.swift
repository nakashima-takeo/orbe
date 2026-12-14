import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 操作ガターの境界条件・回帰検証——見出し下端未到達・オーバースクロールでの範囲逆転防止、
/// 並列リサイズドラッグ中のホバー貫通抑止、複数行 `LineSpan` の先頭行限定ボタン、
/// 見出し＋スクロール下の並列中央ガター描画・当たり一致、並び差し替え時の `rows.version` 一致検証を確かめる。
extension SurfaceActionGutterTests {
  /// 次区画の見出しのみがビューポート下端に見えている複数セクションのインライン `MetalSurfaceStack` で
  /// 範囲逆転クラッシュが起きないこと。
  func testMultiSectionHeaderOnlyAtViewportBottomDoesNotCrash() throws {
    let sectionSize = CGSize(width: 340, height: 180)
    let first = try open(
      "a0\na1\na2\na3\na4\na5\na6\n", name: "a.txt", size: sectionSize, placed: false)
    let second = try open("b0\nb1\nb2\n", name: "b.txt", size: sectionSize, placed: false)
    let pres = SurfacePresentation(
      showsMinimap: false, showsMarks: false, actionGutter: makeGutter())
    first.surface.setPresentation(
      pres,
      rows: SurfaceRows(spans: [
        LineSpan(
          line: 0, gutterFill: 0,
          gutterButtons: GutterButtons(leading: GutterButton(id: 1, style: 0))),
        LineSpan(line: 1),
      ]))
    second.surface.setPresentation(
      pres,
      rows: SurfaceRows(spans: [
        LineSpan(
          line: 0, gutterFill: 0,
          gutterButtons: GutterButtons(leading: GutterButton(id: 2, style: 0))),
        LineSpan(line: 1),
      ]))

    let headerH: CGFloat = 36
    let firstH =
      headerH + CGFloat(first.surface.rows.totalHeight(lineCount: first.document.text.lineCount))
    let viewH = firstH + 12
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: sectionSize.width, height: viewH), scale: 2,
      space: FrameMaterial.defaultSpace, visible: false)
    stack.setSections(
      [
        StackSection(
          id: "s0", header: .init(zone: BoxZone(height: headerH, color: darkGray), height: headerH),
          body: .surface(first.surface)),
        StackSection(
          id: "s1", header: .init(zone: BoxZone(height: headerH, color: purple), height: headerH),
          body: .surface(second.surface)),
      ], layout: StackLayout())
    stack.flush()
    let inlineShot = try stack.pixelShot()
    XCTAssertEqual(inlineShot.rgb(10, viewH - 6), [153, 0, 204], "2 区画目の見出しが下端に描かれる")
    XCTAssertEqual(
      inlineShot.rgb(6, headerH + first.surface.config.lineHeight * 0.5), [255, 0, 0],
      "1 区画目の操作ガターボタンが描かれる")
  }

  /// 単一面および並列区画で画面高を超える上端オーバースクロール時にも範囲逆転クラッシュが起きないこと。
  func testOverscrollActionGutterAndPairOverlayDoNotCrash() throws {
    let pres = SurfacePresentation(
      showsMinimap: false, showsMarks: false, actionGutter: makeGutter())
    let small = try open("x0\nx1\n", name: "c.txt", size: CGSize(width: 240, height: 40))
    small.surface.setPresentation(
      pres, rows: SurfaceRows(spans: [LineSpan(line: 0, gutterFill: 0)]))
    let t = CACurrentMediaTime()
    _ = small.stack.place.scroll.apply(
      ScrollInput(timestamp: t, delta: SIMD2(0, 2000), precise: true, phase: .began))
    XCTAssertLessThan(
      small.stack.place.scroll.peek(at: t).position.y, -40, "前提: 画面高超の上端オーバースクロール")
    _ = try small.stack.pixelShot()

    let pairSize = CGSize(width: 140, height: 40)
    let pLeft = try open("l0\nl1\n", name: "l.txt", size: pairSize, placed: false)
    let pRight = try open("r0\nr1\n", name: "r.txt", size: pairSize, placed: false)
    let foldBand = FoldBand(
      height: 20, background: blue, hoverBackground: green, lineColor: yellow, lineWidth: 1,
      label: nil)
    pLeft.surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false, foldBand: foldBand, actionGutter: makeGutter()),
      rows: SurfaceRows(folds: [0..<1]))
    pRight.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, foldBand: foldBand),
      rows: SurfaceRows(folds: [0..<1]))
    let pSetup = makePairStack(
      left: pLeft.surface, right: pRight.surface, pairSize: pairSize,
      divider: StackLayout.Divider(width: 52, color: yellow, hitWidth: 52, style: .gutter))
    _ = pSetup.stack.place.scroll.apply(
      ScrollInput(timestamp: t, delta: SIMD2(0, 2000), precise: true, phase: .began))
    _ = try pSetup.stack.pixelShot()
  }

  /// 並列リサイズドラッグ中の `refreshPointer()` で下の面の `FoldBand`・`numberSelect`・操作ガターボタンおよび
  /// 見出しボタンへホバーが貫通せず、ドラッグ終了後にホバーが復帰すること。
  func testDividerResizeDragSuppressesHoverOnSurfacesAndHeaderButtons() throws {
    let pairSize = CGSize(width: 200, height: 240)
    let env = try makeDividerDragEnv(pairSize: pairSize)
    let (stack, window, left, headerZone, section, divider) = (
      env.stack, env.window, env.left, env.headerZone, env.section, env.divider
    )
    let view = stack.place.view
    let lineH = left.surface.config.lineHeight
    let dividerPt = CGPoint(x: pairSize.width + 26, y: 36 + lineH * 0.5)
    let headerBtnPt = CGPoint(x: 50, y: 18)
    let numPt = CGPoint(x: left.surface.surfaceLayout.gutter.numbersStart + 6, y: 36 + lineH * 0.5)
    let foldPt = CGPoint(x: 100, y: 36 + CGFloat(left.surface.rows.top(ofBand: 0)) + 11)

    let probePoints: [(CGFloat) -> CGPoint] = [
      { _ in headerBtnPt },
      { _ in numPt },
      { _ in foldPt },
      { leftW in CGPoint(x: leftW + 14, y: 36 + lineH * 0.5) },
      { leftW in CGPoint(x: leftW + 26, y: 36 + CGFloat(left.surface.rows.top(ofBand: 0)) + 11) },
    ]
    try dispatchMouse(view: view, window: window, type: .leftMouseDown, at: dividerPt)
    XCTAssertTrue(stack.press?.isDivider == true)
    for (index, makePt) in probePoints.enumerated() {
      let nextLeftWidth = pairSize.width + CGFloat(index + 1)
      let pt = makePt(nextLeftWidth)
      window.pointer = view.convert(pt, to: nil)
      try dispatchMouse(view: view, window: window, type: .leftMouseDragged, at: pt)
      stack.updateSections(
        [section], layout: StackLayout(leftWidth: nextLeftWidth, divider: divider))
      view.refreshPointer()
      stack.flush()
      XCTAssertNil(left.surface.drawn.foldHover, "ドラッグ中は FoldBand ホバーが貫通しない")
      XCTAssertNil(left.surface.drawn.numberSelectHover, "ドラッグ中は行番号ホバーが貫通しない")
      XCTAssertNil(left.surface.drawn.gutterButtonHover, "ドラッグ中はガターボタンホバーが貫通しない")
      XCTAssertTrue(headerZone.entered.isEmpty, "ドラッグ中は見出しボタン .entered が発火しない")
      XCTAssertTrue(stack.place.box.read { $0.dividerHighlighted }, "ドラッグ中は境強調が維持される")
    }

    window.pointer = view.convert(headerBtnPt, to: nil)
    try dispatchMouse(view: view, window: window, type: .leftMouseUp, at: headerBtnPt)
    XCTAssertEqual(headerZone.entered, [AnyHashable("hdr")])
  }

  private struct DividerDragEnv {
    let stack: MetalSurfaceStack
    let window: PointerWindow
    let left: Opened
    let right: Opened
    let headerZone: HeaderButtonProbeZone
    let section: StackSection
    let divider: StackLayout.Divider
  }

  private func makeDividerDragEnv(pairSize: CGSize) throws -> DividerDragEnv {
    let text = (0..<12).map { "line \($0)" }.joined(separator: "\n") + "\n"
    let left = try open(text, name: "a.txt", size: pairSize, placed: false)
    let right = try open(text, name: "b.txt", size: pairSize, placed: false)
    let foldBand = FoldBand(
      height: 22, background: blue, hoverBackground: green, lineColor: yellow, lineWidth: 1,
      label: nil)
    left.surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false, foldBand: foldBand, actionGutter: makeGutter()),
      rows: SurfaceRows(
        spans: [
          LineSpan(
            line: 0, gutterButtons: GutterButtons(leading: GutterButton(id: 1, style: 0)),
            numberSelectGroup: 1),
          LineSpan(line: 1),
        ],
        folds: [2..<8]))
    right.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, foldBand: foldBand),
      rows: SurfaceRows(folds: [2..<8]))
    let headerZone = HeaderButtonProbeZone(
      height: 36, buttonRect: CGRect(x: 20, y: 6, width: 80, height: 24))
    let divider = StackLayout.Divider(
      width: 52, color: yellow, hitWidth: 52,
      highlight: StackLayout.DividerHighlight(color: red, width: 1), style: .gutter)
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let totalW = pairSize.width * 2 + divider.width
    let window = PointerWindow(
      contentRect: NSRect(x: 0, y: 0, width: totalW, height: pairSize.height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.answersAsKey = true
    window.contentView = stack.place.view
    addTeardownBlock { @MainActor in window.contentView = nil }
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: totalW, height: pairSize.height), scale: 2,
      space: FrameMaterial.defaultSpace, visible: false)
    let section = StackSection(
      id: "pair", header: .init(zone: headerZone, height: 36),
      body: .pair(left: left.surface, right: right.surface))
    stack.setSections([section], layout: StackLayout(leftWidth: pairSize.width, divider: divider))
    stack.flush()
    return DividerDragEnv(
      stack: stack, window: window, left: left, right: right, headerZone: headerZone,
      section: section, divider: divider)
  }

  /// 複数行 `LineSpan` では先頭行のみにボタンを描画・反応させ、2 行目以降は背景塗りと右 1px 線のみ継続すること。
  func testMultiLineSpanOnlyShowsAndReactsButtonOnFirstLine() throws {
    let size = CGSize(width: 340, height: 220)
    let opened = try open("line0\nline1\nline2\nline3\n", name: "a.txt", size: size)
    let surface = opened.surface
    _ = host(opened, size: size)
    let target = ActionGutterRecorder()
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, actionGutter: makeGutter()),
      rows: SurfaceRows(
        spans: [
          LineSpan(
            line: 0, gutterFill: 0,
            gutterButtons: GutterButtons(
              leading: GutterButton(id: 50, style: 0), trailing: GutterButton(id: 51, style: 1))),
          LineSpan(line: 3),
        ],
        actionGutterTarget: target))

    let lineH = surface.config.lineHeight
    let row0Y = surface.topInset + lineH * 0.5
    let row1Y = surface.topInset + lineH * 1.5
    let row2Y = surface.topInset + lineH * 2.5

    let shot = try pixelShot(opened)
    XCTAssertEqual(shot.rgb(6, row0Y), [255, 0, 0], "先頭行 0 には leading ボタン（赤）が描かれる")
    XCTAssertEqual(shot.rgb(30, row0Y), [255, 0, 255], "先頭行 0 には trailing ボタン（マゼンタ）が描かれる")
    for (row, y) in [(1, row1Y), (2, row2Y)] {
      XCTAssertEqual(shot.rgb(6, y), [0, 0, 255], "同一 span の \(row) 行目はボタンなしで青塗りが続く")
      XCTAssertEqual(shot.rgb(30, y), [0, 0, 255], "同一 span の \(row) 行目の右スロットも青塗りのみ")
      XCTAssertEqual(shot.rgb(51.5, y), [0, 255, 255], "同一 span の \(row) 行目も右 1px 線が続く")
    }

    for pt in [
      CGPoint(x: 14, y: row0Y), CGPoint(x: 14, y: row1Y), CGPoint(x: 38, y: row2Y),
    ] {
      try mouse(opened, .leftMouseDown, at: pt)
      try mouse(opened, .leftMouseUp, at: pt)
    }
    XCTAssertEqual(target.pressed, [50], "先頭行のボタンのみ反応し 2〜3 行目では反応しない")
  }

  /// `headerHeight > 0` とスクロールを組み合わせた並列中央ガターの描画・見出し下クリッピング・当たり判定一致を検証する。
  func testPairedCentralGutterWithHeaderAndScrollClipsAndMatchesHitCoordinates() throws {
    let pairSize = CGSize(width: 200, height: 220)
    let headerH: CGFloat = 36
    let text = (0..<24).map { "line \($0)" }.joined(separator: "\n") + "\n"
    let left = try open(text, name: "a.txt", size: pairSize, placed: false)
    let right = try open(text, name: "b.txt", size: pairSize, placed: false)
    let target = ActionGutterRecorder()
    left.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, actionGutter: makeGutter()),
      rows: SurfaceRows(
        spans: [
          LineSpan(
            line: 2, gutterFill: 0,
            gutterButtons: GutterButtons(leading: GutterButton(id: 70, style: 0))),
          LineSpan(line: 3),
          LineSpan(
            line: 5, gutterFill: 0,
            gutterButtons: GutterButtons(trailing: GutterButton(id: 71, style: 1))),
          LineSpan(line: 6),
        ],
        actionGutterTarget: target))
    right.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false), rows: SurfaceRows())

    let setup = makePairStack(
      left: left.surface, right: right.surface, pairSize: pairSize,
      divider: StackLayout.Divider(
        width: 52, color: yellow, hitWidth: 52,
        highlight: StackLayout.DividerHighlight(color: red, width: 1), style: .gutter),
      headerHeight: headerH)
    let lineH = left.surface.config.lineHeight
    let splitLeft = pairSize.width
    // 行 2 が見出し下端を跨ぐ位置へスクロール。
    let scrollY = lineH * 2.5
    setup.stack.adjustScroll(by: scrollY)
    setup.stack.flush()

    let shot = try setup.stack.pixelShot()
    XCTAssertEqual(shot.rgb(splitLeft + 14, headerH - 6), [51, 51, 51], "中央ガターは見出し内へはみ出さない")
    let row5Y = headerH + CGFloat(left.surface.rows.y(ofLine: 5)) - scrollY + lineH * 0.5
    XCTAssertEqual(
      shot.rgb(splitLeft + 30, row5Y), [255, 0, 255], "スクロール後の行 5 trailing ボタンが一致座標に描かれる")

    let btnPt = CGPoint(x: splitLeft + 38, y: row5Y)
    movePointer(setup, to: btnPt)
    XCTAssertEqual(left.surface.drawn.gutterButtonHover, 71, "スクロール後座標でホバーが一致")
    try clickMouse(view: setup.stack.place.view, window: setup.window, at: btnPt)
    XCTAssertEqual(target.pressed, [71], "スクロール後座標のクリックでボタン id=71 が発火")
  }

  /// 単一面 `.gutterButton` で押下〜離しの間に `rows.version` が進む並び差し替え（同じ連番 id 再割当て）が
  /// あると `mouseUp` で誤発火しないこと。
  func testSingleGutterButtonReleaseRejectsStaleRowsVersion() throws {
    let size = CGSize(width: 320, height: 180)
    let opened = try open("a0\na1\na2\n", name: "a.txt", size: size)
    _ = host(opened, size: size)
    let target = ActionGutterRecorder()
    let pres = SurfacePresentation(
      showsMinimap: false, showsMarks: false, actionGutter: makeGutter())
    opened.surface.setPresentation(
      pres,
      rows: SurfaceRows(
        spans: [
          LineSpan(line: 0, gutterButtons: GutterButtons(leading: GutterButton(id: 0, style: 0))),
          LineSpan(line: 1),
        ],
        actionGutterTarget: target))
    let pt = CGPoint(x: 14, y: opened.surface.topInset + opened.surface.config.lineHeight * 0.5)
    try mouse(opened, .leftMouseDown, at: pt)
    opened.surface.setPresentation(
      pres,
      rows: SurfaceRows(
        spans: [
          LineSpan(
            line: 0, gutterFill: 0,
            gutterButtons: GutterButtons(leading: GutterButton(id: 0, style: 1))),
          LineSpan(line: 1),
        ],
        actionGutterTarget: target))
    try mouse(opened, .leftMouseUp, at: pt)
    XCTAssertTrue(target.pressed.isEmpty, "単一面: 押下中の並び差し替えで同一連番 id が誤発火しない")
  }

  /// 並列中央 `.pairGutterButton` でも押下〜離しの間に `rows.version` が進む並び差し替え（同じ連番 id 再割当て）が
  /// あると `mouseUp` で誤発火しないこと。
  func testPairGutterButtonReleaseRejectsStaleRowsVersion() throws {
    let pairSize = CGSize(width: 200, height: 180)
    let left = try open("a0\na1\na2\n", name: "a.txt", size: pairSize, placed: false)
    let right = try open("b0\nb1\nb2\n", name: "b.txt", size: pairSize, placed: false)
    let target = ActionGutterRecorder()
    let pres = SurfacePresentation(
      showsMinimap: false, showsMarks: false, actionGutter: makeGutter())
    left.surface.setPresentation(
      pres,
      rows: SurfaceRows(
        spans: [
          LineSpan(line: 0, gutterButtons: GutterButtons(leading: GutterButton(id: 0, style: 0))),
          LineSpan(line: 1),
        ],
        actionGutterTarget: target))
    right.surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false), rows: SurfaceRows())
    let setup = makePairStack(
      left: left.surface, right: right.surface, pairSize: pairSize,
      divider: StackLayout.Divider(width: 52, color: yellow, hitWidth: 52, style: .gutter))
    let centerBtnPt = CGPoint(x: pairSize.width + 14, y: left.surface.config.lineHeight * 0.5)
    try dispatchMouse(
      view: setup.stack.place.view, window: setup.window, type: .leftMouseDown, at: centerBtnPt)
    left.surface.setPresentation(
      pres,
      rows: SurfaceRows(
        spans: [
          LineSpan(
            line: 0, gutterFill: 0,
            gutterButtons: GutterButtons(leading: GutterButton(id: 0, style: 1))),
          LineSpan(line: 1),
        ],
        actionGutterTarget: target))
    try dispatchMouse(
      view: setup.stack.place.view, window: setup.window, type: .leftMouseUp, at: centerBtnPt)
    XCTAssertTrue(target.pressed.isEmpty, "並列中央: 押下中の並び差し替えで同一連番 id が誤発火しない")
  }
}

@MainActor
private final class HeaderButtonProbeZone: SurfaceZone {
  let height: CGFloat
  let buttonRect: CGRect
  var entered: [AnyHashable] = []

  init(height: CGFloat, buttonRect: CGRect) {
    self.height = height
    self.buttonRect = buttonRect
  }

  func picture(width: CGFloat) -> ZonePicture {
    ZonePicture.single(
      height: height,
      elements: [
        .box(ZoneBox(frame: CGRect(x: 0, y: 0, width: width, height: height), fill: .darkGray)),
        .button(ZoneButton(id: "hdr", frame: buttonRect, cursor: .pointingHand)),
      ])
  }

  func zone(_ event: ZoneEvent) {
    if case .entered(let id) = event { entered.append(id) }
  }
}
