import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import OrbeEditorEngine

extension SurfaceZonesTests {
  private func fieldPoint(_ site: EditingSite, _ offset: Int) throws -> CGPoint {
    let rect = site.textRect(
      NSRange(location: offset, length: 0), row: 0, try XCTUnwrap(site.editingEnvironment()),
      marked: nil)
    return CGPoint(x: rect.minX + 0.5, y: rect.midY)
  }

  func testDraggingFromAFieldSelectionReselectsInTheField() throws {
    let setup = try threaded()
    let (opened, field) = (setup.opened, setup.field)
    let surface = opened.surface
    surface.selectedRange = NSRange(location: 0, length: 5)
    surface.focus(field)
    surface.placed.view.insertText("abcdefghij")
    surface.placed.view.selectAll(nil)
    let site = try XCTUnwrap(surface.fields["reply"])
    let body = text(opened.document)
    try mouse(opened, .leftMouseDown, at: try fieldPoint(site, 2))
    try mouse(opened, .leftMouseDragged, at: try fieldPoint(site, 6))
    try mouse(opened, .leftMouseUp, at: try fieldPoint(site, 6))
    XCTAssertEqual(site.editor.state.cursors.primary.selection, NSRange(location: 2, length: 4))
    XCTAssertEqual(field.string, "abcdefghij")
    XCTAssertEqual(text(opened.document), body, "本文は変わらない")
    XCTAssertEqual(surface.editor.state.cursors.primary.selection, NSRange(location: 0, length: 5))
  }

  func testCharacterIndexAnswersOnlyOverThePrimarySite() throws {
    let setup = try threaded()
    let (opened, field) = (setup.opened, setup.field)
    let surface = opened.surface
    let view = surface.placed.view
    let window = try XCTUnwrap(view.window)
    let screen = { (point: CGPoint) in window.convertPoint(toScreen: view.convert(point, to: nil)) }
    surface.focus(field)
    surface.placed.view.insertText("abcdef")
    let site = try XCTUnwrap(surface.fields["reply"])
    let inField = screen(try fieldPoint(site, 2))
    let inBody = screen(point(opened, row: 1, column: 2))
    XCTAssertEqual(view.characterIndex(for: inField), 2)
    XCTAssertEqual(view.characterIndex(for: inBody), NSNotFound, "主でない本文の字")
    XCTAssertEqual(view.fractionOfDistanceThroughGlyph(for: inBody), 0)
    view.cancelOperation(nil)
    XCTAssertEqual(view.characterIndex(for: inField), NSNotFound, "主でない入力欄の字")
    XCTAssertEqual(view.characterIndex(for: inBody), opened.document.text.lineStart(1) + 2)
  }

  func testDraggingAFieldSelectionSidewaysDoesNotScrollTheBody() throws {
    let opened = try hostedRows(long: true)
    let surface = opened.surface
    let field = ZoneTextField(id: "reply", style: ThreadZone.fieldStyle())
    let thread = ThreadZone(comment: "本文", field: field)
    thread.surface = surface
    surface.setRows(zone(thread, at: 4))
    _ = surface.snapshot()
    XCTAssertGreaterThan(surface.scrollState().limits.maximum.x, 0, "前提: 本文は横に続く")
    surface.focus(field)
    surface.placed.view.insertText("abcdef")
    let site = try XCTUnwrap(surface.fields["reply"])
    let from = try fieldPoint(site, 1)
    let right = CGPoint(x: surface.placed.view.bounds.width + 20, y: from.y)
    try mouse(opened, .leftMouseDown, at: from)
    try mouse(opened, .leftMouseDragged, at: right)
    XCTAssertFalse(surface.placed.view.pointer.isAutoscrolling)
    XCTAssertEqual(surface.scrollPosition.x, 0, "本文は横に送らない")
    XCTAssertEqual(site.editor.state.cursors.primary.selection, NSRange(location: 1, length: 5))
    try mouse(opened, .leftMouseUp, at: right)
  }

  func testAFieldNoticesPrimaryChangesAndARedrawInTheLastNoticeSettlesTheRows() throws {
    let opened = try hostedRows()
    let surface = opened.surface
    let field = ZoneTextField(id: "reply", style: ThreadZone.fieldStyle())
    var showsField = true
    var height: CGFloat = 60
    let zone = PictureZone { _ in
      ZonePicture.single(
        height: height,
        elements: showsField
          ? [.field(ZoneField(frame: CGRect(x: 10, y: 10, width: 200, height: 20), field: field))]
          : [])
    }
    var notices: [Bool] = []
    field.didChangePrimary = { _, primary in
      notices.append(primary)
      if !primary, !showsField {
        height = 200
        surface.redrawZone(zone)
      }
    }
    surface.setRows(self.zone(zone, at: 4))
    let at = viewPoint(surface, zone, CGPoint(x: 100, y: 20))
    try mouse(opened, .leftMouseDown, at: at)
    try mouse(opened, .leftMouseUp, at: at)
    surface.placed.view.cancelOperation(nil)
    surface.focus(field)
    showsField = false
    surface.redrawZone(zone)
    XCTAssertEqual(notices, [true, false, true, false])
    XCTAssertEqual(surface.primary, .body)
    XCTAssertEqual(surface.rows.heights, [200], "外れた知らせの中で描き直した高さ")
    XCTAssertEqual(surface.drawn.rows.heights, [200], "同じ書き込みで材料にも")
  }

  func testLosingFocusUnfocusesTheZoneSelectionAndTheFieldCaret() throws {
    let setup = try threaded()
    let (opened, thread, field) = (setup.opened, setup.thread, setup.field)
    let surface = opened.surface
    surface.updateFocus(true)
    surface.focus(field)
    let serial = try XCTUnwrap(surface.fields["reply"]).serial
    XCTAssertEqual(surface.drawn.fields[serial]?.caret.focused, true)
    surface.updateFocus(false)
    XCTAssertEqual(surface.drawn.fields[serial]?.caret.focused, false, "入力欄のキャレットを描かない")
    surface.updateFocus(true)
    let line = try XCTUnwrap(surface.zones[ObjectIdentifier(thread)]?.hits.lines.first)
    let from = viewPoint(surface, thread, CGPoint(x: line.x(of: 1) + 0.5, y: line.origin.y - 3))
    let to = viewPoint(surface, thread, CGPoint(x: line.x(of: 4) + 0.5, y: line.origin.y - 3))
    try mouse(opened, .leftMouseDown, at: from)
    try mouse(opened, .leftMouseDragged, at: to)
    try mouse(opened, .leftMouseUp, at: to)
    XCTAssertEqual(surface.drawn.zoneSelection?.focused, true)
    surface.updateFocus(false)
    XCTAssertEqual(surface.drawn.zoneSelection?.focused, false, "焦点の無い選択の色")
  }

  func testFinderFilesAreRefusedOverAField() throws {
    let setup = try threaded()
    let (opened, thread, field) = (setup.opened, setup.thread, setup.field)
    let surface = opened.surface
    let hostSide = RecordingHost()
    surface.host = hostSide
    let view = surface.placed.view
    let board = NSPasteboard(name: NSPasteboard.Name("dev.orbe.test.\(UUID().uuidString)"))
    addTeardownBlock { board.releaseGlobally() }
    board.clearContents()
    board.writeObjects([URL(fileURLWithPath: "/tmp/a.txt") as NSURL])
    let drag = FakeDraggingInfo(
      at: view.convert(try fieldPoint(opened, thread), to: nil), pasteboard: board,
      operations: .copy)
    XCTAssertEqual(view.draggingUpdated(drag), [])
    XCTAssertFalse(view.performDragOperation(drag))
    XCTAssertTrue(hostSide.openedFiles.isEmpty, "開かない")
    XCTAssertEqual(field.string, "", "パスも入れない")
  }
}
