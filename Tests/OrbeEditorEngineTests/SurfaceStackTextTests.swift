import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 面の並びが描く絵の選べる文と、主の行き先。並びは、選べる文 2 つ（題と説明）を持つ高さ 100 の絵だけの区画と、30 行の面
/// （上端 100）。壊れると、概要の題や説明を選んでコピーできない、選んでいる間に打った字が本文に入る、本文を押しても選択が
/// 残る、変更ファイルが 0 の PR で ⌘C が効かない。
@MainActor
final class SurfaceStackTextTests: EngineTestCase {
  private struct Hosted {
    let stack: MetalSurfaceStack
    let lead: TitleZone
    let a: Opened
    let board: NSPasteboard
  }

  private func hosted(withSurface: Bool = true) throws -> Hosted {
    let a = try openForStack((0..<30).map { "let a\($0) = \($0)" }.joined(separator: "\n"))
    let lead = TitleZone()
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    var sections = [StackSection(id: "lead", body: .picture(lead))]
    if withSurface { sections.append(StackSection(id: "a", body: .surface(a.surface))) }
    stack.setSections(sections, layout: StackLayout())
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = stack.view
    window.makeFirstResponder(stack.responder)
    stack.place.updateFocus(true)
    stack.flush()
    let board = NSPasteboard(name: NSPasteboard.Name("dev.orbe.test.\(UUID().uuidString)"))
    stack.place.view.pasteboard = board
    addTeardownBlock { @MainActor in
      board.releaseGlobally()
      window.contentView = nil
    }
    return Hosted(stack: stack, lead: lead, a: a, board: board)
  }

  /// 絵 `lead` のまとまり `text` の位置 `offset` の点（並びの view の座標。絵は並びの頭）。
  private func point(_ h: Hosted, _ text: AnyHashable, _ offset: Int) throws -> CGPoint {
    let entry = try XCTUnwrap(h.stack.drawnEntry(of: ObjectIdentifier(h.lead)))
    let line = try XCTUnwrap(entry.hits.lines(of: text).first)
    return CGPoint(x: line.x(of: offset) + 0.5, y: line.origin.y - 3)
  }

  private func mouse(
    _ h: Hosted, _ type: NSEvent.EventType, at point: CGPoint, clicks: Int = 1
  ) throws {
    let view = h.stack.place.view
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: view.convert(point, to: nil), modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: view.window?.windowNumber ?? 0,
        context: nil, eventNumber: 0, clickCount: clicks, pressure: 1))
    switch type {
    case .leftMouseDown: view.mouseDown(with: event)
    case .leftMouseDragged: view.mouseDragged(with: event)
    default: view.mouseUp(with: event)
    }
  }

  private func drag(_ h: Hosted, _ text: AnyHashable, from: Int, to: Int) throws {
    try mouse(h, .leftMouseDown, at: point(h, text, from))
    try mouse(h, .leftMouseDragged, at: point(h, text, to))
    try mouse(h, .leftMouseUp, at: point(h, text, to))
  }

  /// 絵の文をドラッグで選ぶと、主が並びの絵の文になり、⌘C はその部分をコピーし、打った字は本文に入らず、キーの行き先の面は
  /// 焦点の無い姿になる。本文を押すと主は面へ戻り、選択は解ける。
  func testDraggingSelectsPictureTextAndPressingTheBodyReturnsThePrimary() throws {
    let h = try hosted()
    h.stack.keySurface = h.a.surface
    XCTAssertTrue(h.a.surface.focused, "前提: キーの行き先の面に焦点がある")
    try drag(h, TitleZone.title, from: 2, to: 9)
    XCTAssertEqual(h.stack.place.primary, .stackText)
    XCTAssertFalse(h.a.surface.focused, "キーの行き先の面は焦点の無い姿")
    let view = h.stack.place.view
    view.copy(nil)
    XCTAssertEqual(h.board.string(forType: .string), "ell req")
    view.insertText("Z")
    XCTAssertTrue(text(h.a.document).hasPrefix("let a0"), "打った字は本文に入らない")
    let config = h.a.surface.config
    try mouse(
      h, .leftMouseDown,
      at: CGPoint(
        x: config.columnWidth(lineCount: 30) + config.cell, y: 100 + config.lineHeight / 2))
    XCTAssertEqual(h.stack.place.primary, .keySurface)
    XCTAssertNil(h.stack.textSelection, "本文を押せば選択は解ける")
    XCTAssertTrue(h.a.surface.focused)
  }

  /// ⌘A はまとまり全体を選び、Esc は選択を解いて主を面へ戻す。メニューはコピーと全選択だけが有効。
  func testSelectAllAndEscape() throws {
    let h = try hosted()
    h.stack.keySurface = h.a.surface
    try mouse(h, .leftMouseDown, at: point(h, TitleZone.body, 3), clicks: 2)
    try mouse(h, .leftMouseUp, at: point(h, TitleZone.body, 3), clicks: 2)
    let view = h.stack.place.view
    view.copy(nil)
    XCTAssertEqual(h.board.string(forType: .string), "description", "ダブルクリックは語")
    view.selectAll(nil)
    view.copy(nil)
    XCTAssertEqual(h.board.string(forType: .string), TitleZone.bodyText)
    let paste = NSMenuItem(title: "", action: #selector(MetalTextView.paste(_:)), keyEquivalent: "")
    XCTAssertFalse(view.validateMenuItem(paste))
    view.cancelOperation(nil)
    XCTAssertEqual(h.stack.place.primary, .keySurface)
    XCTAssertNil(h.stack.textSelection)
  }

  /// キーの行き先の面が主を名乗ると（選択を置く——同じ主を置き直すのも含む）、主は面へ戻る。
  func testSurfaceClaimingThePrimaryReturnsIt() throws {
    let h = try hosted()
    h.stack.keySurface = h.a.surface
    try drag(h, TitleZone.title, from: 0, to: 4)
    h.a.surface.selectedRange = h.a.surface.selectedRange
    XCTAssertEqual(h.stack.place.primary, .keySurface)
    XCTAssertNil(h.stack.textSelection)
  }

  /// キーの行き先の面が無い並びでも選んでコピーできる。
  func testCopyingWorksWithoutAKeySurface() throws {
    let h = try hosted(withSurface: false)
    try drag(h, TitleZone.title, from: 0, to: 4)
    h.stack.place.view.copy(nil)
    XCTAssertEqual(h.board.string(forType: .string), "Spel")
  }

  /// 描き直しで選んだまとまりが消えると、選択は解けて主は面へ戻る。残れば選択も残る。
  func testRedrawingDropsTheSelectionOnlyWhenTheTextIsGone() throws {
    let h = try hosted()
    try drag(h, TitleZone.body, from: 0, to: 4)
    h.lead.hovered = true
    h.stack.redrawZone(h.lead)
    XCTAssertNotNil(h.stack.textSelection, "まとまりが残る描き直しでは残る")
    h.lead.showsBody = false
    h.stack.redrawZone(h.lead)
    XCTAssertNil(h.stack.textSelection)
    XCTAssertEqual(h.stack.place.primary, .keySurface)
  }

  /// 絵の選べる文の上の押下だけが焦点を取り、文の無い所の押下は取らない。ポインタは文の上で I ビーム。
  func testOnlyPressesOnPictureTextTakeFocus() throws {
    let h = try hosted()
    let view = h.stack.place.view
    XCTAssertFalse(view.takesNoFocus(at: try point(h, TitleZone.title, 2)))
    XCTAssertTrue(view.takesNoFocus(at: CGPoint(x: 700, y: 90)))
    XCTAssertEqual(h.stack.cursor(at: try point(h, TitleZone.title, 2)), .iBeam)
    XCTAssertEqual(h.stack.cursor(at: CGPoint(x: 700, y: 90)), .arrow)
  }

  /// 選択の地は、選んだ絵の区画の番号と焦点の有無を添えて、置き場の材料に書かれる。
  func testSelectionIsWrittenToThePlaceMaterial() throws {
    let h = try hosted()
    try drag(h, TitleZone.title, from: 0, to: 4)
    h.stack.flush()
    let selection = try XCTUnwrap(h.stack.place.box.read { $0.textSelection })
    XCTAssertEqual(selection.index, 0)
    XCTAssertFalse(selection.header)
    XCTAssertEqual(selection.rects.count, 1)
    XCTAssertTrue(selection.focused)
  }

  /// 高さの変わらない絵の描き直しは、区画の列を置き直さない（手間が区画の数に依らない）。高さが変われば置き直す。
  func testRedrawingAPictureOfTheSameHeightKeepsTheSectionList() throws {
    let h = try hosted()
    h.lead.hovered = true
    h.stack.redrawZone(h.lead)
    XCTAssertFalse(h.stack.listDirty)
    h.stack.flush()
    h.lead.showsBody = false
    h.stack.redrawZone(h.lead)
    XCTAssertTrue(h.stack.listDirty)
  }
}

/// 題と説明の 2 つの選べる文を縦に並べた絵（高さ 100。説明を隠せば高さ 60）。ホバーの印は文の位置を変えない。
@MainActor
private final class TitleZone: SurfaceZone {
  static let title: AnyHashable = "title"
  static let body: AnyHashable = "body"
  static let bodyText = "A description of the change"
  var hovered = false
  var showsBody = true

  func picture(width: CGFloat) -> ZonePicture {
    var texts = [
      ZoneText.laid(
        Self.title, ThreadZone.content("Spell request"), origin: CGPoint(x: 10, y: 24))
    ]
    if showsBody {
      texts.append(
        ZoneText.laid(Self.body, ThreadZone.content(Self.bodyText), origin: CGPoint(x: 10, y: 60)))
    }
    let mark = ZoneBox(
      frame: CGRect(x: 600, y: 4, width: 20, height: 20),
      fill: hovered ? NSColor.white : NSColor.gray)
    return ZonePicture.single(
      height: showsBody ? 100 : 60, elements: [.box(mark)], texts: texts)
  }

  func zone(_ event: ZoneEvent) {}
}
