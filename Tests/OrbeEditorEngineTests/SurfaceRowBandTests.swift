import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

/// 行の境に置く値型の全幅飾り帯（`RowBand`・G3）——レイアウトと集計からの除外、単一面と並列 `.pair` 跨ぎの描画、
/// 通常の境線の差し引きとホバー強調線の維持、見出し下での切り取り、非インタラクティブな当たりとドラッグ選択の連続性を確かめる。
@MainActor
final class SurfaceRowBandTests: EngineTestCase {
  private let size = CGSize(width: 360, height: 300)
  private let red = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
  private let green = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
  private let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
  private let blueHalf = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 0.5)
  private let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
  private let yellow = NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)

  private struct BandOptions {
    var height: CGFloat = 26
    var background: NSColor?
    var topLine: RowBand.BandLine?
    var leadingBar: LeadingBar?
    var icon: NSImage?
    var title: String = "Section"
    var subtitle: String?
    var trailing: String?
  }

  /// 1 色で塗った `NSImage` を作る（アイコン描画の検証用）。
  private func solidImage(size side: CGFloat, color: NSColor) -> NSImage {
    let image = NSImage(size: NSSize(width: side, height: side))
    image.lockFocus()
    color.setFill()
    NSRect(x: 0, y: 0, width: side, height: side).fill()
    image.unlockFocus()
    return image
  }

  /// テスト用の `RowBand` を組む。
  private func makeBand(_ options: BandOptions = BandOptions()) -> RowBand {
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

  /// `.band` は帯の高さだけ占め、差し込んだ行や並列対の項目数から除外され、編集の行シフトと帯の高さ更新に追従する。
  func testBandLayoutExclusionShiftAndHeightUpdate() throws {
    let opened = try open("line0\nline1\nline2\nline3\n", name: "a.txt", size: size)
    let surface = opened.surface
    let lineHeight = Double(surface.config.lineHeight)
    let rows = SurfaceRows(insertions: [RowInsertion(line: 2, content: .band(0))])
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, rowBands: [makeBand()]),
      rows: rows)

    XCTAssertTrue(surface.rows.hasRowBands)
    XCTAssertEqual(surface.rows.insertedCount, 0, ".band は差し込んだ行に含めない")
    XCTAssertEqual(
      surface.rows.itemCount, opened.document.text.lineCount, ".band は並列の項目数に含めない")
    XCTAssertEqual(surface.rows.y(ofLine: 2), 2 * lineHeight + 26, accuracy: 0.001)
    XCTAssertEqual(
      surface.rows.lineRow(of: RowPosition(line: 2, offset: -1)), LineRow(line: 2),
      ".band は LineRow の差し込んだ行に含めず直下の文書行へ落とす")

    // 帯より上へ 1 行足すと、帯の境界行が 1 つ下へずれる。
    surface.selectedRange = NSRange(location: 0, length: 0)
    surface.placed.view.insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
    surface.flush()
    XCTAssertEqual(surface.rows.boundaries, [3], "編集で .band の境界行がシフトする")
    XCTAssertEqual(surface.rows.y(ofLine: 3), 3 * lineHeight + 26, accuracy: 0.001)

    // 同じ差し込みのまま帯の高さだけ変えると、レイアウトの高さが追従する。
    let shiftedRows = SurfaceRows(insertions: [RowInsertion(line: 3, content: .band(0))])
    surface.setPresentation(
      SurfacePresentation(
        showsMinimap: false, showsMarks: false, rowBands: [makeBand(BandOptions(height: 40))]),
      rows: shiftedRows)
    XCTAssertEqual(surface.rows.y(ofLine: 3), 3 * lineHeight + 40, accuracy: 0.001)
  }

  /// 単一面で背景・水平破線の上線・左端縦バー・アイコン・見出し・副見出し・右注記が描かれ、狭幅時は右注記が省略される。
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
      rows: SurfaceRows(insertions: [RowInsertion(line: 1, content: .band(0))]))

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
    XCTAssertTrue(hasLabelInk(in: shot, x: 30..<130, y: (topY + 6)..<(topY + 22)), "見出しが描かれる")
    XCTAssertTrue(
      hasLabelInk(in: shot, x: (size.width - 90)..<(size.width - 10), y: (topY + 6)..<(topY + 22)),
      "広い幅では右注記が描かれる")

    // 幅を狭めて左見出しと右注記の間隔が 8pt 未満になると、右注記のみ省略される。
    let narrowWidth: CGFloat = 190
    surface.placeStateDidChange(size: CGSize(width: narrowWidth, height: size.height))
    let narrowShot = try pixelShot(opened)
    XCTAssertFalse(
      hasLabelInk(
        in: narrowShot, x: 140..<(narrowWidth - 10), y: (topY + 6)..<(topY + 22)),
      "狭幅では右注記が省略され背景のみになる")
  }

  /// 並列 `.pair` の跨ぎ飾り帯——通常 1px 境線は帯の縦区間だけ差し引かれ、境線ホバーの強調線は帯の上まで全高で描かれ、
  /// 見出しの下へスクロールすると見出しの下端で切り取られる。
  func testPairedSpanningBandExcludesNormalDividerPreservesHighlightAndClipsUnderHeader() throws {
    let pairSize = CGSize(width: 240, height: 220)
    let headerHeight: CGFloat = 24
    let setup = try makePairedBandStack(pairSize: pairSize, headerHeight: headerHeight)
    let lineHeight = setup.left.surface.config.lineHeight
    let dividerX = pairSize.width + 0.5
    let totalWidth = pairSize.width * 2 + 1
    let bandTopY = headerHeight + lineHeight
    let bandMidY = bandTopY + 14

    // 1. 通常状態: 帯の上下は緑の 1px 境線、帯の内部（半透明青）では通常境線が差し引かれている。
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

    // 2. 帯上の境線をホバーすると、強調線（赤）が帯の上を含めて途切れず描かれる。
    setup.window.pointer = setup.stack.place.view.convert(
      CGPoint(x: dividerX, y: bandMidY), to: nil)
    setup.stack.place.view.refreshPointer()
    let highlighted = try setup.stack.pixelShot()
    XCTAssertEqual(highlighted.rgb(dividerX, bandMidY), [255, 0, 0], "ホバー強調線は帯の上にも描かれる")
    XCTAssertEqual(
      highlighted.rgb(dividerX, headerHeight + lineHeight * 0.5), [255, 0, 0], "帯の上も強調される")

    // 3. 見出しの下へスクロールすると、見出し領域に帯がはみ出さず切り取られる。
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

  /// 単一面の `.rowBand` は選択を変えず右クリックメニューも出さないが、本文から始めたドラッグ選択は帯を跨いで連続する。
  func testSingleSurfaceRowBandIgnoresClicksAndAllowsDragSelectionAcross() throws {
    let opened = try open("alpha\nbeta\ngamma\n", name: "a.txt", size: size)
    let surface = opened.surface
    let view = surface.placed.view
    view.frame = NSRect(origin: .zero, size: size)
    surface.setPresentation(
      SurfacePresentation(showsMinimap: false, showsMarks: false, rowBands: [makeBand()]),
      rows: SurfaceRows(insertions: [RowInsertion(line: 1, content: .band(0))]))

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

    let rightEvent = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: view.convert(bandPoint, to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: view.window?.windowNumber ?? 0,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    XCTAssertNil(view.menu(for: rightEvent), "帯の右クリックはメニューを出さない")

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

  /// 並列 `.pair` で左面の `.rowBand` を押しても、右面の `keySurface`・フォーカス・キャレットを奪わない。
  func testPairedRowBandClickDoesNotStealKeySurfaceOrSelection() throws {
    let pairSize = CGSize(width: 240, height: 220)
    let left = try open("left0\nleft1\n", name: "l.txt", size: pairSize, placed: false)
    let right = try open("right0\nright1\n", name: "r.txt", size: pairSize, placed: false)
    let presentation = SurfacePresentation(
      showsMinimap: false, showsMarks: false, rowBands: [makeBand()])
    let rows = SurfaceRows(insertions: [RowInsertion(line: 1, content: .band(0))])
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

  private struct PairedBandSetup {
    let stack: MetalSurfaceStack
    let window: PointerWindow
    let left: Opened
    let right: Opened
  }

  /// 見出し付き `.pair` 区画とポインタ窓を組む（跨ぎ帯・境線差し引き・ホバー強調・クリップ検証用）。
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
    let rows = SurfaceRows(insertions: [RowInsertion(line: 1, content: .band(0))])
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
            zone: SolidHeaderZone(
              height: headerHeight, color: NSColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1)),
            height: headerHeight),
          body: .pair(left: left.surface, right: right.surface))
      ], layout: layout)
    stack.flush()
    return PairedBandSetup(stack: stack, window: window, left: left, right: right)
  }

  /// 矩形領域内に青系の地から離れた文字（白・黄）の画素があるか。
  private func hasLabelInk(
    in shot: PixelShot, x: Range<CGFloat>, y: Range<CGFloat>
  ) -> Bool {
    stride(from: y.lowerBound, to: y.upperBound, by: 1).contains { py in
      stride(from: x.lowerBound, to: x.upperBound, by: 1).contains { px in
        let rgb = shot.rgb(px, py)
        return rgb[0] > 40 || rgb[1] > 40
      }
    }
  }
}

/// 1 色で塗りつぶす固定高の見出しゾーン（クリップ検証用）。
@MainActor
private final class SolidHeaderZone: SurfaceZone {
  private let height: CGFloat
  private let color: NSColor

  init(height: CGFloat, color: NSColor) {
    self.height = height
    self.color = color
  }

  func picture(width: CGFloat) -> ZonePicture {
    ZonePicture.single(
      height: height,
      elements: [
        .box(ZoneBox(frame: CGRect(x: 0, y: 0, width: width, height: height), fill: color))
      ])
  }

  func zone(_ event: ZoneEvent) {}
}
