import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// `RowBand` の非インタラクティブ入力遮断・複数帯と単一面/並列切替・色空間変化時の再描画検証。
extension SurfaceRowBandTests {
  /// 並列 `.pair` で左面の `.rowBand` を押しても、右面の `keySurface`・フォーカス・キャレットを奪わない。
  func testPairedRowBandClickDoesNotStealKeySurfaceOrSelection() throws {
    let pairSize = CGSize(width: 240, height: 220)
    let left = try open("left0\nleft1\n", name: "l.txt", size: pairSize, placed: false)
    let right = try open("right0\nright1\n", name: "r.txt", size: pairSize, placed: false)
    let presentation = SurfacePresentation(
      showsMinimap: false, showsMarks: false, rowBands: [makeBand()])
    let rows = SurfaceRows(insertions: [RowInsertion(line: 1, content: .rowBand(0))])
    left.surface.setPresentation(presentation, rows: rows)
    right.surface.setPresentation(presentation, rows: rows)

    let stack = stackPair(left.surface, right.surface, size: pairSize)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: pairSize.width * 2 + 1, height: pairSize.height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = stack.place.view
    window.makeFirstResponder(stack.responder)
    stack.place.updateFocus(true)
    right.surface.selectedRange = NSRange(location: 3, length: 0)
    addTeardownBlock { @MainActor in window.contentView = nil }

    let leftBandPoint = CGPoint(x: 40, y: CGFloat(left.surface.rows.top(ofBlock: 0) + 13))
    let view = stack.place.view
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: view.convert(leftBandPoint, to: nil), modifierFlags: [],
          timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
    }
    XCTAssertTrue(stack.keySurfaceIfMounted === right.surface, "左面の帯押下で keySurface は移らない")
    XCTAssertTrue(right.surface.focused)
    XCTAssertEqual(right.surface.selectedRange, NSRange(location: 3, length: 0))
  }

  /// `.rowBand` は他ビューから `firstResponder` を奪わず、ドロップと IME 座標問い合わせを拒否する。
  func testRowBandDoesNotStealFocusAndRejectsDropAndIME() throws {
    let text = "https://example.com\nalpha\nbeta\n"
    let setup = try makeHostedBandWindow(text: text)
    let (opened, view, window) = (setup.opened, setup.view, setup.window)
    let bandPoint = setup.bandPoint

    window.makeFirstResponder(setup.otherField)
    let hitView = view.hitTest(view.convert(bandPoint, to: setup.container))
    XCTAssertTrue(hitView is FocuslessHitView, "帯上の hitTest は FocuslessHitView へ落ちる")
    XCTAssertFalse(hitView?.acceptsFirstResponder ?? true)
    let down = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .leftMouseDown, location: view.convert(bandPoint, to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    hitView?.mouseDown(with: down)
    XCTAssertFalse(window.firstResponder === view, "帯クリックで本文面へ焦点が移らない")

    let board = NSPasteboard(name: NSPasteboard.Name("dev.orbe.test.\(UUID().uuidString)"))
    addTeardownBlock { board.releaseGlobally() }
    board.clearContents()
    board.setString("DROPPED", forType: .string)
    XCTAssertEqual(board.string(forType: .string), "DROPPED", "前提: ペーストボードに文字列が入っている")
    let bodyPoint = CGPoint(
      x: opened.surface.surfaceLayout.text.minX + 20,
      y: opened.surface.topInset + 0.5 * opened.surface.config.lineHeight)
    let bodyDrag = FakeDraggingInfo(at: view.convert(bodyPoint, to: nil), pasteboard: board)
    XCTAssertNotEqual(view.draggingUpdated(bodyDrag), [], "前提: 本文行は同じペーストボードを受け入れる")
    let drag = FakeDraggingInfo(at: view.convert(bandPoint, to: nil), pasteboard: board)
    XCTAssertEqual(view.draggingUpdated(drag), [], "帯上はドロップを受けない")
    XCTAssertFalse(view.performDragOperation(drag), "帯上へのドロップは失敗する")
    XCTAssertEqual(
      opened.document.text.substring(NSRange(location: 0, length: opened.document.text.length)),
      text, "帯上へのドロップで本文が変わらない")

    let screenBand = window.convertPoint(toScreen: view.convert(bandPoint, to: nil))
    XCTAssertEqual(view.characterIndex(for: screenBand), NSNotFound, "帯上は IME 座標を持たない")
  }

  /// `.rowBand` へポインタが移ると URL 下線が消えて矢印カーソルになり、最終行の後の帯へのドラッグ選択は本文末尾まで伸びる。
  func testRowBandClearsLinkPointerAndEndsTrailingDragAtDocumentEnd() throws {
    let setup = try makeHostedBandWindow(text: "https://example.com\nalpha\nbeta\n")
    let (opened, view) = (setup.opened, setup.view)
    let (bandPoint, trailingBandPoint) = (setup.bandPoint, setup.trailingBandPoint)
    let surface = opened.surface
    let config = surface.config

    surface.updateFocus(true)
    let urlPoint = CGPoint(
      x: surface.surfaceLayout.text.minX + 4 * config.cell,
      y: surface.topInset + 0.5 * config.lineHeight)
    view.pointer.updatePointer(
      at: view.convert(urlPoint, to: nil), flags: .command, of: surface, in: view)
    surface.flush()
    XCTAssertNotNil(surface.material.read().linkPointer, "前提: URL 上で⌘を押すと下線が付く")
    view.pointer.updatePointer(
      at: view.convert(bandPoint, to: nil), flags: .command, of: surface, in: view)
    surface.flush()
    XCTAssertNil(surface.material.read().linkPointer, "帯上へ動くと URL 下線が消える")
    XCTAssertEqual(NSCursor.current, NSCursor.arrow, "帯上のポインタは矢印")

    let start = CGPoint(
      x: surface.surfaceLayout.text.minX + 1.3 * config.cell,
      y: surface.topInset + CGFloat(surface.rows.y(ofLine: 1)) + 0.5 * config.lineHeight)
    try mouse(opened, .leftMouseDown, at: start)
    try mouse(opened, .leftMouseDragged, at: trailingBandPoint)
    try mouse(opened, .leftMouseUp, at: trailingBandPoint)
    XCTAssertEqual(
      NSMaxRange(surface.selectedRange), opened.document.text.length,
      "最終行の後の帯へのドラッグ選択は本文末尾まで届く")
  }

  /// 1 区画に複数帯（上段・下段・下端線）を置くと各帯の縦区間だけ通常境線が抜けて間の行は残り、
  /// 同一面を `.pair` ↔ `.surface` で切り替えると単一面描画が正しく切り替わる。
  func testMultipleBandsDividerSubtractionAndPairedSingleSwitching() throws {
    let pairSize = CGSize(width: 240, height: 260)
    let setup = try makeMultiBandPairStack(pairSize: pairSize)
    let (stack, layout) = (setup.stack, setup.layout)
    let (left, right) = (setup.left, setup.right)
    let totalWidth = pairSize.width * 2 + 1
    let dividerX = pairSize.width + 0.5
    let lineHeight = left.surface.config.lineHeight

    let pairedShot = try stack.pixelShot()
    let band0Mid = CGFloat(left.surface.rows.top(ofBlock: 0)) + 10
    let row1Mid = CGFloat(left.surface.rows.y(ofLine: 1)) + lineHeight * 0.5
    let band1Mid = CGFloat(left.surface.rows.top(ofBlock: 1)) + 10
    let row2Mid = CGFloat(left.surface.rows.y(ofLine: 2)) + lineHeight * 0.5
    let band2Mid = CGFloat(left.surface.rows.top(ofBlock: 2)) + 1
    let row3Mid = CGFloat(left.surface.rows.y(ofLine: 3)) + lineHeight * 0.5
    XCTAssertLessThan(pairedShot.rgb(dividerX, band0Mid)[1], 10, "上段帯で通常境線が差し引かれる")
    XCTAssertEqual(pairedShot.rgb(dividerX, row1Mid), [0, 255, 0], "上段帯と下段帯の間の行に境線が残る")
    XCTAssertLessThan(pairedShot.rgb(dividerX, band1Mid)[1], 10, "下段帯で通常境線が差し引かれる")
    XCTAssertEqual(pairedShot.rgb(dividerX, row2Mid), [0, 255, 0], "下段帯と下端線の間の行に境線が残る")
    XCTAssertEqual(pairedShot.rgb(dividerX, band2Mid), [255, 255, 0], "下端線帯は境線に遮られず全幅で描かれる")
    XCTAssertEqual(pairedShot.rgb(dividerX, row3Mid), [0, 255, 0], "下端線の下に通常境線が戻る")

    stack.setSections([StackSection(id: "s", body: .surface(left.surface))], layout: layout)
    stack.flush()
    let singleShot = try stack.pixelShot()
    XCTAssertTrue(
      hasLabelInk(
        in: singleShot, x: (totalWidth - 50)..<(totalWidth - 8),
        y: (band0Mid - 8)..<(band0Mid + 8)),
      ".pair → .surface 切替で単一面自身の帯描画が復活する")

    stack.setSections(
      [StackSection(id: "p", body: .pair(left: left.surface, right: right.surface))],
      layout: layout)
    stack.flush()
    let backPaired = try stack.pixelShot()
    XCTAssertFalse(
      hasLabelInk(
        in: backPaired, x: (pairSize.width - 50)..<(pairSize.width - 8),
        y: (band0Mid - 8)..<(band0Mid + 8)),
      ".surface → .pair 復帰で左面単独の帯描画が再び抑止される")
  }

  /// `zones` を持たず飾り帯アイコンのみを持つ面で色空間が sRGB から Display P3 へ変わったとき、
  /// 飾り帯のアイコン画素も新しい色空間で描き直される。
  func testRowBandIconRepaintsWhenColorSpaceChangesWithoutZones() throws {
    let opened = try open("line0\nline1\n", name: "a.txt", size: size)
    let surface = opened.surface
    let band = makeBand(
      BandOptions(height: 28, background: blue, icon: solidImage(size: 12, color: red)))
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, rowBands: [band]),
      rows: SurfaceRows(insertions: [RowInsertion(line: 1, content: .rowBand(0))]))
    let midY = surface.topInset + CGFloat(surface.rows.top(ofBlock: 0)) + 14

    let srgbShot = try pixelShot(opened)
    XCTAssertEqual(srgbShot.rgb(18, midY), [255, 0, 0], "前提: sRGB で純赤アイコンが描かれる")

    let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
    surface.placed.viewStateDidChange(size: size, scale: 2, space: p3, visible: false)
    let p3Shot = try pixelShot(opened)
    let iconP3 = p3Shot.rgb(18, midY)
    XCTAssertLessThan(
      iconP3[0], 245,
      "Display P3 へ変換された sRGB 赤は R < 245 になる")
    XCTAssertGreaterThan(iconP3[1], 30, "Display P3 変換後の緑成分が出る")
  }

  /// 空白文字を含む `RowBand` と見出しテキストを `.pair` 区画に載せても `atlasDirty` が立たず描画ループが停止する。
  func testPairedBandAndHeaderWithWhitespaceStopRenderLoop() throws {
    let pairSize = CGSize(width: 240, height: 220)
    let left = try open("line0\nline1\n", name: "l.txt", size: pairSize, placed: false)
    let right = try open("line0\nline1\n", name: "r.txt", size: pairSize, placed: false)
    let band = makeBand(
      BandOptions(
        height: 26, background: blueHalf, title: "HEAD → index", trailing: "Editable on right"))
    let presentation = SurfacePresentation(
      showsMinimap: false, showsMarks: false, rowBands: [band])
    let rows = SurfaceRows(insertions: [RowInsertion(line: 1, content: .rowBand(0))])
    left.surface.setPresentation(presentation, rows: rows)
    right.surface.setPresentation(presentation, rows: rows)

    let totalWidth = pairSize.width * 2 + 1
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let layout = StackLayout(
      leftWidth: pairSize.width,
      divider: StackLayout.Divider(width: 1, color: green, hitWidth: 8, highlight: nil))
    let headerFont = NSFont.systemFont(ofSize: 12)
    let header = PictureZone { width in
      ZonePicture.single(
        height: 24,
        elements: [
          .box(ZoneBox(frame: CGRect(x: 0, y: 0, width: width, height: 24), fill: self.blue)),
          .text(
            ZoneTextLine(
              origin: CGPoint(x: 8, y: 16),
              runs: [ZoneTextRun("Open File", font: headerFont, color: self.white)])),
        ])
    }
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: totalWidth, height: pairSize.height), scale: 2,
      space: FrameMaterial.defaultSpace, visible: true)
    stack.setSections(
      [
        StackSection(
          id: "pair", header: StackSection.Header(zone: header, height: 24),
          body: .pair(left: left.surface, right: right.surface))
      ], layout: layout)
    stack.flush()

    let driver = HeadlessDriver()
    driver.start()
    defer { driver.stop() }
    waitForPipelines()
    let id = stack.place.id
    let target = driver.bind(id)
    XCTAssertTrue(
      waitUntil(5) { target.acquired > 0 && driver.isPaused(id) },
      "空白グリフを含む跨ぎ帯と見出しを描画した後に刻みが止まる")
    let dirty = RenderThread.shared.performAndWait { $0.place(id)?.atlasDirty ?? true }
    XCTAssertFalse(dirty, "空白グリフで atlasDirty が立たない")
  }

  // MARK: - 補助

  private struct HostedBandWindow {
    let opened: Opened
    let view: MetalTextView
    let window: NSWindow
    let container: NSView
    let otherField: NSTextField
    let bandPoint: CGPoint
    let trailingBandPoint: CGPoint
  }

  private struct MultiBandPairStack {
    let stack: MetalSurfaceStack
    let left: Opened
    let right: Opened
    let layout: StackLayout
  }

  private func makeHostedBandWindow(text: String) throws -> HostedBandWindow {
    let opened = try open(text, name: "a.txt", size: size)
    let surface = opened.surface
    let view = surface.placed.view
    view.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: CGSize(width: size.width, height: size.height + 40)),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let container = NSView(frame: window.contentView!.bounds)
    let otherField = NSTextField(frame: NSRect(x: 0, y: size.height, width: 200, height: 24))
    container.addSubview(view)
    container.addSubview(otherField)
    window.contentView = container
    addTeardownBlock { @MainActor in window.contentView = nil }

    let endLine = opened.document.text.lineCount
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, rowBands: [makeBand()]),
      rows: SurfaceRows(insertions: [
        RowInsertion(line: 1, content: .rowBand(0)),
        RowInsertion(line: endLine, content: .rowBand(0)),
      ]))
    let bandPoint = CGPoint(
      x: surface.surfaceLayout.text.minX + 20,
      y: surface.topInset + CGFloat(surface.rows.top(ofBlock: 0) + 13))
    let trailingBandPoint = CGPoint(
      x: surface.surfaceLayout.text.minX + 20,
      y: surface.topInset + CGFloat(surface.rows.top(ofBlock: 1) + 13))
    return HostedBandWindow(
      opened: opened, view: view, window: window, container: container, otherField: otherField,
      bandPoint: bandPoint, trailingBandPoint: trailingBandPoint)
  }

  private func makeMultiBandPairStack(pairSize: CGSize) throws -> MultiBandPairStack {
    let text = (0..<12).map { "row \($0)" }.joined(separator: "\n")
    let left = try open(text, name: "l.txt", size: pairSize, placed: false)
    let right = try open(text, name: "r.txt", size: pairSize, placed: false)
    let upperCap = makeBand(
      BandOptions(height: 20, background: blueHalf, title: "Staged", trailing: "RO"))
    let lowerCap = makeBand(
      BandOptions(height: 20, background: blueHalf, title: "Unstaged", trailing: "EDIT"))
    let bottomLine = RowBand(height: 2, background: yellow)
    let presentation = SurfacePresentation(
      showsMinimap: false, showsMarks: false, rowBands: [upperCap, lowerCap, bottomLine])
    let rows = SurfaceRows(insertions: [
      RowInsertion(line: 1, content: .rowBand(0)),
      RowInsertion(line: 2, content: .rowBand(1)),
      RowInsertion(line: 3, content: .rowBand(2)),
    ])
    left.surface.setPresentation(presentation, rows: rows)
    right.surface.setPresentation(presentation, rows: rows)

    let totalWidth = pairSize.width * 2 + 1
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let layout = StackLayout(
      leftWidth: pairSize.width,
      divider: StackLayout.Divider(
        width: 1, color: green, hitWidth: 8,
        highlight: StackLayout.DividerHighlight(color: red, width: 3)))
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: totalWidth, height: pairSize.height), scale: 2,
      space: FrameMaterial.defaultSpace, visible: false)
    stack.setSections(
      [StackSection(id: "p", body: .pair(left: left.surface, right: right.surface))],
      layout: layout)
    stack.flush()
    return MultiBandPairStack(stack: stack, left: left, right: right, layout: layout)
  }
}
