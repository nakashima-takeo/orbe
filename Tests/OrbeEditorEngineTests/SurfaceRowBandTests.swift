import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceRowBandTests: EngineTestCase {
  let size = CGSize(width: 360, height: 300)
  let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
  let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
  let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
  let blueHalf = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 0.5)
  let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
  let yellow = NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)

  struct BandOptions {
    var height: CGFloat = 26
    var background: NSColor?
    var topLine: RowBand.BandLine?
    var leadingBar: LeadingBar?
    var icon: NSImage?
    var title: String = "Section"
    var subtitle: String?
    var trailing: String?
  }

  func solidImage(size side: CGFloat, color: NSColor) -> NSImage {
    NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
      color.setFill()
      rect.fill()
      return true
    }
  }

  func makeBand(_ options: BandOptions = BandOptions()) -> RowBand {
    let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
    let subFont = NSFont.systemFont(ofSize: 11, weight: .regular)
    return RowBand(
      height: options.height, background: options.background ?? blue, topLine: options.topLine,
      leadingBar: options.leadingBar,
      leading: RowBand.Leading(
        inset: 12,
        icon: options.icon.map { RowBand.Icon(image: $0, size: 12, spacing: 6) },
        title: RowBand.Label(text: options.title, font: font, color: white),
        subtitle: options.subtitle.map {
          RowBand.Subtitle(label: RowBand.Label(text: $0, font: subFont, color: yellow), spacing: 8)
        }),
      trailing: options.trailing.map {
        RowBand.Trailing(inset: 12, label: RowBand.Label(text: $0, font: subFont, color: white))
      })
  }

  func testBandLayoutExclusionShiftAndHeightUpdate() throws {
    let opened = try open("line0\nline1\nline2\nline3\n", name: "a.txt", size: size)
    let surface = opened.surface
    let lineHeight = Double(surface.config.lineHeight)
    let rows = SurfaceRows(insertions: [RowInsertion(line: 2, content: .rowBand(0))])
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, rowBands: [makeBand()]),
      rows: rows)

    XCTAssertTrue(surface.rows.hasRowBands)
    XCTAssertEqual(surface.rows.insertedCount, 0, ".rowBand は差し込んだ行に含めない")
    XCTAssertEqual(
      surface.rows.itemCount, opened.document.text.lineCount, ".rowBand は並列の項目数に含めない")
    XCTAssertEqual(surface.rows.y(ofLine: 2), 2 * lineHeight + 26, accuracy: 0.001)
    XCTAssertEqual(
      surface.rows.lineRow(of: RowPosition(line: 2, offset: -1)), LineRow(line: 2),
      ".rowBand は LineRow の差し込んだ行に含めず直下の文書行へ落とす")

    surface.selectedRange = NSRange(location: 0, length: 0)
    surface.placed.view.insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
    surface.flush()
    XCTAssertEqual(surface.rows.boundaries, [3], "編集で .rowBand の境界行がシフトする")
    XCTAssertEqual(surface.rows.y(ofLine: 3), 3 * lineHeight + 26, accuracy: 0.001)

    let shiftedRows = SurfaceRows(insertions: [RowInsertion(line: 3, content: .rowBand(0))])
    surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false, rowBands: [makeBand(BandOptions(height: 40))]),
      rows: shiftedRows)
    XCTAssertEqual(surface.rows.y(ofLine: 3), 3 * lineHeight + 40, accuracy: 0.001)
  }

  func testSingleSurfaceRenderingDashedTopLineAndNarrowTrailingOmission() throws {
    let opened = try open("line0\nline1\nline2\n", name: "a.txt", size: size)
    let surface = opened.surface
    let band = makeBand(
      BandOptions(
        height: 28, background: blue,
        topLine: RowBand.BandLine(color: yellow, width: 2, dash: RowBand.Dash(on: 4, off: 4)),
        leadingBar: LeadingBar(width: 4, color: green),
        icon: solidImage(size: 12, color: red),
        title: "LongTitle", subtitle: "Sub", trailing: "RIGHT_NOTE"))
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, rowBands: [band]),
      rows: SurfaceRows(insertions: [RowInsertion(line: 1, content: .rowBand(0))]))

    let shot = try pixelShot(opened)
    let topY = surface.topInset + CGFloat(surface.rows.top(ofBlock: 0))
    let midY = topY + 14

    XCTAssertEqual(shot.rgb(1, midY), [0, 255, 0], "左端縦バーが描かれる")
    let dashSamples = stride(from: CGFloat(10), to: CGFloat(60), by: 1).map {
      shot.rgb($0, topY + 0.5)
    }
    let dashOn = dashSamples.filter { $0[0] > 240 && $0[1] > 240 && $0[2] < 20 }.count
    let dashOff = dashSamples.filter { $0[0] < 20 && $0[1] < 20 && $0[2] > 240 }.count
    XCTAssertGreaterThan(dashOn, 15, "破線の線区間が描かれる")
    XCTAssertGreaterThan(dashOff, 15, "破線の隙間区間は背景が抜ける")

    XCTAssertEqual(shot.rgb(18, midY), [255, 0, 0], "アイコンが描かれる")
    XCTAssertTrue(
      hasColorInk(in: shot, x: 30..<100, y: (topY + 6)..<(topY + 22)) {
        $0[0] > 180 && $0[1] > 180 && $0[2] > 180
      }, "主見出し（白）が描かれる")
    XCTAssertTrue(
      hasColorInk(in: shot, x: 85..<145, y: (topY + 6)..<(topY + 22)) {
        $0[0] > 180 && $0[1] > 180 && $0[2] < 80
      }, "副見出し（黄）が主見出しと別色で描かれる")
    XCTAssertTrue(
      hasLabelInk(in: shot, x: (size.width - 90)..<(size.width - 10), y: (topY + 6)..<(topY + 22)),
      "広い幅では右注記が描かれる")

    let narrowWidth: CGFloat = 190
    surface.placeStateDidChange(size: CGSize(width: narrowWidth, height: size.height))
    let narrowShot = try pixelShot(opened)
    XCTAssertTrue(
      hasColorInk(in: narrowShot, x: 30..<100, y: (topY + 6)..<(topY + 22)) {
        $0[0] > 180 && $0[1] > 180 && $0[2] > 180
      }, "狭幅でも左の主見出しは残る")
    XCTAssertFalse(
      hasLabelInk(
        in: narrowShot, x: 140..<(narrowWidth - 10), y: (topY + 6)..<(topY + 22)),
      "狭幅では右注記が省略され背景のみになる")
  }

  func testPairedSpanningBandExcludesNormalDividerPreservesHighlightAndClipsUnderHeader() throws {
    let pairSize = CGSize(width: 240, height: 220)
    let headerHeight: CGFloat = 24
    let setup = try makePairedBandStack(pairSize: pairSize, headerHeight: headerHeight)
    let lineHeight = setup.left.surface.config.lineHeight
    let dividerX = pairSize.width + 0.5
    let totalWidth = pairSize.width * 2 + 1
    let bandTopY = headerHeight + lineHeight
    let bandMidY = bandTopY + 14

    let normal = try setup.stack.pixelShot()
    XCTAssertEqual(normal.rgb(dividerX, headerHeight + lineHeight * 0.5), [0, 255, 0], "帯の上は通常境線")
    XCTAssertEqual(normal.rgb(dividerX, bandTopY + 28 + lineHeight * 0.5), [0, 255, 0], "帯の下は通常境線")
    let bandAtDivider = normal.rgb(dividerX, bandMidY)
    let bandAtLeft = normal.rgb(pairSize.width - 20, bandMidY)
    XCTAssertEqual(bandAtDivider, bandAtLeft, "帯の縦区間では通常 1px 境線が差し引かれ半透明の地色と一致する")
    XCTAssertLessThan(bandAtDivider[1], 10, "通常境線の緑が透けていない")
    XCTAssertEqual(normal.rgb(18, bandMidY), [255, 0, 0], "跨ぎ帯のアイコンが描かれる")
    XCTAssertTrue(
      hasLabelInk(
        in: normal, x: (totalWidth - 55)..<(totalWidth - 10), y: (bandTopY + 6)..<(bandTopY + 22)),
      "跨ぎ帯の右注記が右面の右端に描かれる")
    XCTAssertFalse(
      hasLabelInk(
        in: normal, x: (pairSize.width - 55)..<(pairSize.width - 10),
        y: (bandTopY + 6)..<(bandTopY + 22)),
      "並列では左面単独の帯は描かれない")

    setup.window.pointer = setup.stack.place.view.convert(
      CGPoint(x: dividerX, y: bandMidY), to: nil)
    setup.stack.place.view.refreshPointer()
    let highlighted = try setup.stack.pixelShot()
    XCTAssertEqual(highlighted.rgb(dividerX, bandMidY), [255, 0, 0], "ホバー強調線は帯の上にも描かれる")
    XCTAssertEqual(
      highlighted.rgb(dividerX, headerHeight + lineHeight * 0.5), [255, 0, 0], "帯の上も強調される")

    setup.window.pointer = CGPoint(x: -100, y: -100)
    setup.stack.place.view.refreshPointer()
    setup.stack.place.scroll.commit(
      ScrollBox.Commit(
        material: nil, remeasure: nil, limits: nil, position: SIMD2(0, Double(lineHeight) + 14)))
    let scrolled = try setup.stack.pixelShot()
    XCTAssertLessThan(scrolled.rgb(pairSize.width - 20, headerHeight - 4)[2], 70, "見出しへはみ出さない")
    XCTAssertGreaterThan(
      scrolled.rgb(pairSize.width - 20, headerHeight + 6)[2], 110, "見出しの下端より下では帯が見える")
  }

  func testSingleSurfaceRowBandIgnoresClicksAndAllowsDragSelectionAcross() throws {
    let opened = try open("alpha\nbeta\ngamma\n", name: "a.txt", size: size)
    let surface = opened.surface
    let view = surface.placed.view
    view.frame = NSRect(origin: .zero, size: size)
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, rowBands: [makeBand()]),
      rows: SurfaceRows(insertions: [RowInsertion(line: 1, content: .rowBand(0))]))

    let bandPoint = CGPoint(
      x: surface.surfaceLayout.text.minX + 20,
      y: surface.topInset + CGFloat(surface.rows.top(ofBlock: 0) + 13))
    if case .rowBand = surface.target(at: bandPoint) {
    } else {
      XCTFail("帯上の target は .rowBand であること")
    }
    XCTAssertTrue(view.takesNoFocus(at: bandPoint))

    surface.selectedRange = NSRange(location: 2, length: 0)
    try mouse(opened, .leftMouseDown, at: bandPoint)
    try mouse(opened, .leftMouseUp, at: bandPoint)
    XCTAssertEqual(surface.selectedRange, NSRange(location: 2, length: 0), "帯クリックで選択は動かない")

    let hostSide = RecordingHost()
    surface.host = hostSide
    let rightEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: view.convert(bandPoint, to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: view.window?.windowNumber ?? 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    XCTAssertNil(view.menu(for: rightEvent), "帯の右クリックはメニューを出さない")
    let bodyRightPt = CGPoint(
      x: surface.surfaceLayout.text.minX + 12,
      y: surface.topInset + CGFloat(surface.rows.y(ofLine: 0)) + 0.5 * surface.config.lineHeight)
    let bodyRightEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: view.convert(bodyRightPt, to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: view.window?.windowNumber ?? 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    XCTAssertNotNil(view.menu(for: bodyRightEvent), "前提: 本文の右クリックはメニューを返す")

    let config = surface.config
    let start = CGPoint(
      x: surface.surfaceLayout.text.minX + 1.3 * config.cell,
      y: surface.topInset + CGFloat(surface.rows.y(ofLine: 0)) + 0.5 * config.lineHeight)
    let end = CGPoint(
      x: surface.surfaceLayout.text.minX + 3.3 * config.cell,
      y: surface.topInset + CGFloat(surface.rows.y(ofLine: 2)) + 0.5 * config.lineHeight)
    try mouse(opened, .leftMouseDown, at: start)
    try mouse(opened, .leftMouseDragged, at: bandPoint)
    XCTAssertGreaterThanOrEqual(
      NSMaxRange(surface.selectedRange), opened.document.text.lineStart(1),
      "帯上のドラッグで直下の文書行まで選択が進む")
    try mouse(opened, .leftMouseDragged, at: end)
    try mouse(opened, .leftMouseUp, at: end)
    XCTAssertEqual(surface.selectedRange.location, 1)
    XCTAssertEqual(NSMaxRange(surface.selectedRange), opened.document.text.lineStart(2) + 3)
  }

  private struct PairedBandSetup {
    let stack: MetalSurfaceStack
    let window: PointerWindow
    let left: Opened
    let right: Opened
  }

  private func makePairedBandStack(pairSize: CGSize, headerHeight: CGFloat) throws
    -> PairedBandSetup
  {
    let text = (0..<20).map { "row \($0)" }.joined(separator: "\n")
    let left = try open(text, name: "a.txt", size: pairSize, placed: false)
    let right = try open(text, name: "b.txt", size: pairSize, placed: false)
    let band = makeBand(
      BandOptions(
        height: 28, background: blueHalf, topLine: RowBand.BandLine(color: yellow, width: 1),
        icon: solidImage(size: 12, color: red), title: "Group", trailing: "TAG"))
    let presentation = SurfacePresentation(
      showsMinimap: false, showsMarks: false, rowBands: [band])
    let rows = SurfaceRows(insertions: [RowInsertion(line: 1, content: .rowBand(0))])
    left.surface.setPresentation(presentation, rows: rows)
    right.surface.setPresentation(presentation, rows: rows)

    let totalWidth = pairSize.width * 2 + 1
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    let window = PointerWindow(
      contentRect: NSRect(x: 0, y: 0, width: totalWidth, height: pairSize.height),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.answersAsKey = true
    window.contentView = stack.place.view
    addTeardownBlock { @MainActor in window.contentView = nil }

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
      [
        StackSection(
          id: "pair",
          header: StackSection.Header(
            zone: BoxZone(
              height: headerHeight, color: NSColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1)),
            height: headerHeight),
          body: .pair(left: left.surface, right: right.surface))
      ], layout: layout)
    stack.flush()
    return PairedBandSetup(stack: stack, window: window, left: left, right: right)
  }

  func hasLabelInk(
    in shot: PixelShot, x: Range<CGFloat>, y: Range<CGFloat>
  ) -> Bool {
    hasColorInk(in: shot, x: x, y: y) { $0[0] > 40 || $0[1] > 40 }
  }

  func hasColorInk(
    in shot: PixelShot, x: Range<CGFloat>, y: Range<CGFloat>, predicate: ([Int]) -> Bool
  ) -> Bool {
    stride(from: y.lowerBound, to: y.upperBound, by: 1).contains { py in
      stride(from: x.lowerBound, to: x.upperBound, by: 1).contains { px in
        predicate(shot.rgb(px, py))
      }
    }
  }
}
