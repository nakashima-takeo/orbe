import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceZonesTests: EngineTestCase {
  let size = CGSize(width: 600, height: 400)

  func hostedRows(_ count: Int = 80, long: Bool = false) throws -> Opened {
    let opened = try open(rows(count, width: long ? 400 : 10), size: size, wraps: !long)
    opened.surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
    _ = host(opened, size: size)
    return opened
  }

  func zone(_ zone: SurfaceZone, at line: Int) -> SurfaceRows {
    SurfaceRows(insertions: [RowInsertion(line: line, content: .zone(zone))])
  }

  func testAZoneIsAskedAtTheTextWidthAndDrawnWithTheText() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let box = BoxZone(height: 50)
    surface.setRows(zone(box, at: 4))
    XCTAssertEqual(box.widths, [surface.surfaceLayout.text.width])
    XCTAssertEqual(surface.rows.heights, [50])
    XCTAssertEqual(surface.rows.y(ofLine: 4), 4 * 18 + 50)
    let x = surface.surfaceLayout.text.minX + 30
    let top = surface.config.topInset + CGFloat(surface.rows.top(ofBlock: 0))
    var shot = try pixelShot(opened)
    XCTAssertEqual(shot.rgb(x, top + 1), [255, 0, 0], "絵の差し込みの上端の内側")
    XCTAssertEqual(shot.rgb(x, top + 49), [255, 0, 0], "絵の差し込みの下端の内側")
    XCTAssertNotEqual(shot.rgb(x, top - 1), [255, 0, 0], "上の行は絵の差し込みの外")
    XCTAssertNotEqual(shot.rgb(x, top + 51), [255, 0, 0], "下の行は絵の差し込みの外")
    surface.scroll(toFirstLine: 2.5)
    shot = try pixelShot(opened)
    XCTAssertEqual(shot.rgb(x, top - 2.5 * 18 + 1), [255, 0, 0], "スクロールしても本文と同じ位置")
    XCTAssertNotEqual(shot.rgb(x, top - 2.5 * 18 - 1), [255, 0, 0])
  }

  func testRedrawingAZoneAboveKeepsTheFirstVisibleLine() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let box = BoxZone(height: 40)
    surface.setRows(zone(box, at: 5))
    surface.scroll(toFirstLine: 20)
    surface.flush()
    let offset = surface.scrollPosition.y - surface.rows.y(ofLine: 20)
    box.height = 90
    surface.redrawZone(box)
    surface.flush()
    XCTAssertEqual(surface.rows.heights, [90])
    XCTAssertEqual(surface.scrollPosition.y - surface.rows.y(ofLine: 20), offset, accuracy: 1e-9)
    surface.redrawZone(BoxZone(height: 10))
    XCTAssertEqual(surface.rows.heights, [90], "置いていない絵の差し込みは何もしない")
  }

  func testAZoneBelowTheTopInsideABlockKeepsTheReadLine() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let source = InsertedText()
    let upper = source.lines((0..<20).map { "u\($0)" })
    let lower = source.lines((0..<10).map { "d\($0)" })
    let box = BoxZone(height: 108.5)
    let placed = { (zones: [SurfaceZone]) in
      SurfaceRows(
        insertions: [RowInsertion(line: 30, content: .lines(upper))]
          + zones.map { RowInsertion(line: 30, content: .zone($0)) }
          + [RowInsertion(line: 30, content: .lines(lower))],
        sources: [source])
    }
    surface.setRows(placed([box]))
    surface.scroll(toFirstLine: 30 + 5.25)
    surface.flush()
    let read = { surface.scrollPosition.y - surface.rows.top(ofBlock: 0) }
    let offset = read()
    XCTAssertEqual(offset, 5.25 * 18, accuracy: 1e-9, "前提: 塊の頭の u0 から数えて u5 の中を先頭に読む")
    surface.setRows(placed([]))
    surface.flush()
    XCTAssertEqual(read(), offset, accuracy: 1e-9, "絵の差し込みが外れても u5 は動かない")
    box.height = 230.25
    surface.setRows(placed([box]))
    surface.flush()
    XCTAssertEqual(read(), offset, accuracy: 1e-9, "高さの違う絵の差し込みが戻っても u5 は動かない")
  }

  func testFractionalZoneHeightsKeepTheFirstVisibleLine() throws {
    let opened = try hostedRows(1_000)
    let surface = opened.surface
    let lines = Array(stride(from: 3, to: 1_000, by: 4))
    let boxes = lines.map { _ in BoxZone(height: 30.3) }
    surface.setRows(
      SurfaceRows(
        insertions: zip(lines, boxes).map { RowInsertion(line: $0, content: .zone($1)) }))
    surface.flush()
    var moved: [Int] = []
    for line in 1..<990 {
      surface.scroll(to: RowPosition(line: line))
      surface.flush()
      guard let above = lines.lastIndex(where: { $0 <= line }) else { continue }
      boxes[above].height = boxes[above].height == 30.3 ? 61.7 : 30.3
      surface.redrawZone(boxes[above])
      surface.flush()
      if surface.viewport.top != RowPosition(line: line) { moved.append(line) }
    }
    XCTAssertEqual(moved, [])
  }

  func testAZoneIsAskedAgainWhenTheTextWidthChanges() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let thread = ThreadZone(
      comment: String(repeating: "幅で折り返す本文。", count: 12))
    surface.setRows(zone(thread, at: 3))
    let wide = surface.rows.heights[0]
    surface.placeStateDidChange(size: CGSize(width: 320, height: 400), scale: 2, visible: false)
    XCTAssertEqual(thread.widths.count, 2)
    XCTAssertEqual(thread.widths.last, surface.surfaceLayout.text.width)
    XCTAssertGreaterThan(surface.rows.heights[0], wide, "狭くなれば折り返しが増えて高くなる")
    let narrow = surface.surfaceLayout.text.width
    surface.replaceAll(with: rows(10_000))
    XCTAssertLessThan(surface.surfaceLayout.text.width, narrow, "前提: 行番号の桁が増えた")
    XCTAssertEqual(thread.widths.last, surface.surfaceLayout.text.width, "桁が増えた幅で問い直す")
  }

  func testTheTopShadowAndTheHorizontalScrollbarStayAboveZones() throws {
    let opened = try hostedRows(long: true)
    let surface = opened.surface
    let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    surface.setRows(zone(BoxZone(height: 400, color: white), at: 2))
    surface.scroll(toFirstLine: 3)
    let shot = try pixelShot(opened)
    let x = surface.surfaceLayout.text.minX + 100
    XCTAssertEqual(shot.rgb(x, 30), [255, 255, 255], "前提: 絵の差し込みの白")
    XCTAssertLessThan(shot.rgb(x, 0.5)[0], 250, "上端の影が絵の差し込みの上に出る")
    XCTAssertGreaterThan(surface.scrollState().limits.maximum.x, 0, "前提: 横に続く")
    let bar = surface.surfaceLayout.horizontalScrollbar
    XCTAssertNotEqual(shot.rgb(x, bar.maxY - 1), [255, 255, 255], "横スクロールバーの縁が絵の差し込みの上に出る")
  }

  func testPointsOverAZoneTargetFieldsButtonsTextAndSpace() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let field = ZoneTextField(id: "reply", style: ThreadZone.fieldStyle())
    let thread = ThreadZone(comment: "選べる本文", field: field)
    surface.setRows(zone(thread, at: 4))
    let hits = try XCTUnwrap(surface.zones[ObjectIdentifier(thread)]?.hits)
    let point = { (local: CGPoint) in self.viewPoint(surface, thread, local) }
    guard case .field(let site) = surface.target(at: point(center(hits.fields[0].frame))) else {
      return XCTFail("入力欄")
    }
    XCTAssertTrue(site.field === field)
    guard case .button(_, let button) = surface.target(at: point(center(hits.buttons[0].frame)))
    else { return XCTFail("押せる場所") }
    XCTAssertEqual(button.id, ThreadZone.resolve)
    let line = hits.lines[0]
    guard
      case .zoneText(_, let text, let offset) = surface.target(
        at: point(CGPoint(x: line.origin.x + 1, y: line.origin.y - 3)))
    else { return XCTFail("選べる文") }
    XCTAssertEqual(text, ThreadZone.commentText)
    XCTAssertEqual(offset, 0)
    let space = point(CGPoint(x: 10, y: 10))
    guard case .zoneSpace = surface.target(at: space) else { return XCTFail("絵の差し込みの、ほかに当たらない所") }
    XCTAssertEqual(surface.hit(space)?.offset, opened.document.text.lineStart(4))
    XCTAssertNil(surface.character(at: space))
    guard case .body = surface.target(at: point(CGPoint(x: 10, y: -5))) else {
      return XCTFail("絵の差し込みの外は本文")
    }
  }

  func testButtonsGetHoverAndPress() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let field = ZoneTextField(id: "reply", style: ThreadZone.fieldStyle())
    let thread = ThreadZone(comment: "本文", field: field)
    surface.setRows(zone(thread, at: 4))
    let hits = try XCTUnwrap(surface.zones[ObjectIdentifier(thread)]?.hits)
    let resolve = viewPoint(surface, thread, center(hits.buttons[0].frame))
    surface.focus(field)
    surface.hover(at: resolve)
    XCTAssertEqual(thread.events, [.entered(ThreadZone.resolve)])
    surface.hover(at: viewPoint(surface, thread, CGPoint(x: 5, y: 5)))
    XCTAssertEqual(thread.events.last, .exited(ThreadZone.resolve))
    try mouse(opened, .leftMouseDown, at: resolve)
    try mouse(opened, .leftMouseUp, at: resolve)
    XCTAssertEqual(thread.events.last, .pressed(ThreadZone.resolve))
    XCTAssertEqual(surface.primary, .field("reply"), "押下は主を変えない")
    let count = thread.events.count
    try mouse(opened, .leftMouseDown, at: resolve)
    try mouse(opened, .leftMouseUp, at: viewPoint(surface, thread, CGPoint(x: 5, y: 5)))
    XCTAssertEqual(thread.events.count, count, "外で離せば押下でない")
  }

  func viewPoint(_ surface: MetalTextSurface, _ zone: SurfaceZone, _ local: CGPoint) -> CGPoint {
    let block = surface.rows.block(ofZone: ObjectIdentifier(zone)) ?? 0
    return CGPoint(
      x: surface.surfaceLayout.text.minX + local.x,
      y: surface.config.topInset
        + CGFloat(surface.rows.top(ofBlock: block) - surface.scrollPosition.y)
        + local.y)
  }

  func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
}
