import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 面の並びが描く絵の選べる文と、主の行き先。並びは、選べる文 2 つ（題と説明）と重なる押せる場所を持つ高さ 100 の
/// 絵だけの区画と、30 行の面（上端 100）。壊れると、概要の題や説明を選んでコピーできない、選んでいる間に打った字が本文に
/// 入る、本文を押したり入力欄を開いたりしても選択が残る、変更ファイルが 0 の PR で ⌘C が効かない、高さの変わらない
/// 描き直しで全区画を渡し直す。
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

  /// 絵 `zone` のまとまり `text` の位置 `offset` の点（並びの view の座標）。
  private func point(
    _ h: Hosted, in zone: SurfaceZone, _ text: AnyHashable, _ offset: Int, top: CGFloat = 0
  ) throws -> CGPoint {
    let entry = try XCTUnwrap(h.stack.drawnEntry(of: ObjectIdentifier(zone)))
    let line = try XCTUnwrap(entry.hits.lines(of: text).first)
    return CGPoint(x: line.x(of: offset) + 0.5, y: top + line.origin.y - 3)
  }

  private func point(_ h: Hosted, _ text: AnyHashable, _ offset: Int) throws -> CGPoint {
    try point(h, in: h.lead, text, offset)
  }

  private func mouse(
    _ h: Hosted, _ type: NSEvent.EventType, at point: CGPoint, clicks: Int = 1,
    flags: NSEvent.ModifierFlags = []
  ) throws {
    let view = h.stack.place.view
    let event = try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: view.convert(point, to: nil), modifierFlags: flags,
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

  private func copyString(_ h: Hosted) -> String? {
    h.board.clearContents()
    h.stack.place.view.copy(nil)
    return h.board.string(forType: .string)
  }

  private func validates(_ view: MetalTextView, _ selector: Selector) -> Bool {
    view.validateMenuItem(NSMenuItem(title: "", action: selector, keyEquivalent: ""))
  }

  /// 絵の文をドラッグで選ぶと、⌘C はその部分をコピーし、打鍵・入力文脈・スクロールキーは本文へ届かず、キーの行き先の面は
  /// 焦点の無い姿になる。本文を押すと主は面へ戻り、選択は解けて打鍵できる。
  func testDraggingSelectsPictureTextAndPressingTheBodyReturnsThePrimary() throws {
    let h = try hosted()
    h.stack.keySurface = h.a.surface
    let view = h.stack.place.view
    XCTAssertTrue(h.a.surface.focused, "前提: キーの行き先の面に焦点がある")
    XCTAssertNotNil(view.inputContext, "前提: 編集可能面では入力の文脈がある")
    try drag(h, TitleZone.title, from: 2, to: 9)
    XCTAssertFalse(h.a.surface.focused, "キーの行き先の面は焦点の無い姿")
    XCTAssertNil(view.inputContext, "絵の文の選択中は入力の文脈を持たない")
    XCTAssertEqual(copyString(h), "ell req")
    view.insertText("Z")
    view.scrollPageDown(nil)
    XCTAssertTrue(text(h.a.document).hasPrefix("let a0"), "打った字は本文に入らない")
    XCTAssertEqual(h.stack.position.y, 0, accuracy: 0.001, "スクロールキーも効かない")

    let config = h.a.surface.config
    try mouse(
      h, .leftMouseDown,
      at: CGPoint(
        x: config.columnWidth(lineCount: 30) + config.cell, y: 100 + config.lineHeight / 2))
    XCTAssertTrue(h.a.surface.focused)
    XCTAssertNotNil(view.inputContext)
    XCTAssertEqual(copyString(h), "let a0 = 0\n", "本文を押せば絵の文の選択が解け、本文のコピーに戻る")
  }

  /// ダブルクリック・⇧クリック・⌘A で選び、メニューはコピーと全選択だけが有効。Esc で選択が解けて本文へ戻る。
  func testSelectAllShiftClickAndEscape() throws {
    let h = try hosted()
    h.stack.keySurface = h.a.surface
    let view = h.stack.place.view
    try mouse(h, .leftMouseDown, at: point(h, TitleZone.body, 3), clicks: 2)
    try mouse(h, .leftMouseUp, at: point(h, TitleZone.body, 3), clicks: 2)
    XCTAssertEqual(copyString(h), "description", "ダブルクリックは語")
    try mouse(h, .leftMouseDown, at: point(h, TitleZone.body, 16), flags: .shift)
    try mouse(h, .leftMouseUp, at: point(h, TitleZone.body, 16), flags: .shift)
    XCTAssertEqual(copyString(h), "description of", "⇧クリックで選択を伸ばす")

    view.selectAll(nil)
    XCTAssertEqual(copyString(h), TitleZone.bodyText)
    XCTAssertTrue(validates(view, #selector(MetalTextView.copy(_:))))
    XCTAssertTrue(validates(view, #selector(MetalTextView.selectAll(_:))))
    XCTAssertFalse(validates(view, #selector(MetalTextView.paste(_:))))
    XCTAssertFalse(validates(view, #selector(MetalTextView.cut(_:))))

    view.cancelOperation(nil)
    XCTAssertTrue(h.a.surface.focused, "Esc で本文に焦点が戻る")
    XCTAssertEqual(copyString(h), "let a0 = 0\n", "Esc で絵の文の選択が解け、本文のコピーに戻る")
  }

  /// キーの行き先の面が主を名乗る（同じ主の再設定・入力欄を開く・別面をキーの行き先にする）と、絵の文の選択は解けて
  /// 主が面へ移る（入力欄へ打鍵できる）。
  func testSurfaceClaimingThePrimaryOrFocusingAFieldReturnsIt() throws {
    let h = try hosted()
    h.stack.keySurface = h.a.surface
    let field = ZoneTextField(id: "reply", style: ThreadZone.fieldStyle())
    let thread = ThreadZone(comment: "comment", field: field)
    thread.surface = h.a.surface
    h.a.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 0, content: .zone(thread))]))
    h.stack.flush()

    try drag(h, TitleZone.title, from: 0, to: 4)
    h.a.surface.selectedRange = h.a.surface.selectedRange
    XCTAssertTrue(h.a.surface.focused, "同じ主を置き直しても面へ戻る")
    XCTAssertEqual(copyString(h), "let a0 = 0\n")

    try drag(h, TitleZone.title, from: 0, to: 4)
    h.a.surface.focus(field)
    h.stack.place.view.insertText("hi")
    XCTAssertEqual(field.string, "hi", "選択中に c 等で入力欄を開けば入力欄へ打鍵が届く")

    let b = try openForStack("let b0 = 0")
    h.stack.setSections(
      [
        StackSection(id: "lead", body: .picture(h.lead)),
        StackSection(id: "a", body: .surface(h.a.surface)),
        StackSection(id: "b", body: .surface(b.surface)),
      ], layout: StackLayout())
    h.stack.flush()
    try drag(h, TitleZone.title, from: 0, to: 4)
    h.stack.keySurface = b.surface
    XCTAssertTrue(b.surface.focused, "キーの行き先の面を替えても絵の文から主が移る")
    XCTAssertEqual(copyString(h), "let b0 = 0\n")
  }

  /// キーの行き先の面が無い並び（変更ファイル 0 の PR）でも、選んで ⌘C・⌘A・Esc とメニュー判定が働く。
  func testCopyingSelectAllAndEscapeWorkWithoutAKeySurface() throws {
    let h = try hosted(withSurface: false)
    let view = h.stack.place.view
    try drag(h, TitleZone.title, from: 0, to: 4)
    XCTAssertEqual(copyString(h), "Spel")
    XCTAssertTrue(validates(view, #selector(MetalTextView.copy(_:))))
    XCTAssertTrue(validates(view, #selector(MetalTextView.selectAll(_:))))
    XCTAssertFalse(validates(view, #selector(MetalTextView.paste(_:))))
    view.selectAll(nil)
    XCTAssertEqual(copyString(h), "Spell request")
    view.cancelOperation(nil)
    XCTAssertNil(copyString(h), "Esc で選択が解ける")
  }

  /// 描き直しで選んだまとまりが残れば選択も残り、まとまりが消える・区画が消える・並びを閉じると選択は解ける。
  func testRedrawingOrRemovingDropsTheSelectionWhenTheTextIsGone() throws {
    let h = try hosted()
    h.stack.keySurface = h.a.surface
    try drag(h, TitleZone.body, from: 0, to: 4)
    h.lead.hovered = true
    h.stack.redrawZone(h.lead)
    XCTAssertEqual(copyString(h), "A de", "まとまりが残る描き直しでは選択が残る")

    h.lead.showsBody = false
    h.stack.redrawZone(h.lead)
    XCTAssertEqual(copyString(h), "let a0 = 0\n", "まとまりが消えれば選択が解け本文のコピーに戻る")
    XCTAssertTrue(h.a.surface.focused)

    try drag(h, TitleZone.title, from: 0, to: 4)
    h.stack.setSections([StackSection(id: "a", body: .surface(h.a.surface))], layout: StackLayout())
    XCTAssertEqual(copyString(h), "let a0 = 0\n", "区画が列から消えれば選択が解ける")
    XCTAssertTrue(h.a.surface.focused)

    h.stack.setSections([StackSection(id: "lead", body: .picture(h.lead))], layout: StackLayout())
    h.stack.flush()
    try drag(h, TitleZone.title, from: 0, to: 4)
    h.stack.close()
    XCTAssertNil(copyString(h), "並びを閉じれば選択は解ける")
  }

  /// 選べる文の上だけが焦点を取り I ビームになる（押せる場所と重なる点はボタン優先で焦点を取らない）。見出しの絵の文も選べる。
  func testOnlyPressesOnPictureTextTakeFocusAndHeaderTextIsSelectable() throws {
    let h = try hosted()
    let view = h.stack.place.view
    XCTAssertFalse(view.takesNoFocus(at: try point(h, TitleZone.title, 2)))
    XCTAssertTrue(view.takesNoFocus(at: CGPoint(x: 700, y: 90)))
    XCTAssertTrue(view.takesNoFocus(at: TitleZone.overlapPoint), "押せる場所と重なる点はボタン優先")
    XCTAssertEqual(h.stack.cursor(at: try point(h, TitleZone.title, 2)), .iBeam)
    XCTAssertEqual(h.stack.cursor(at: CGPoint(x: 700, y: 90)), .arrow)

    let header = HeaderTextZone()
    h.stack.setSections(
      [
        StackSection(
          id: "a", header: StackSection.Header(zone: header, height: 36),
          body: .surface(h.a.surface))
      ], layout: StackLayout())
    h.stack.flush()
    try mouse(h, .leftMouseDown, at: point(h, in: header, HeaderTextZone.id, 0))
    try mouse(h, .leftMouseDragged, at: point(h, in: header, HeaderTextZone.id, 6))
    try mouse(h, .leftMouseUp, at: point(h, in: header, HeaderTextZone.id, 6))
    XCTAssertEqual(copyString(h), "Header")
  }

  /// 選択の地は絵区画に描画され、焦点の有無で描かれる色が変わる。
  func testSelectionDrawsWithFocusedAndUnfocusedColors() throws {
    let h = try hosted()
    let band = { (shot: PixelShot) -> [UInt8] in
      let rowBytes = shot.width * 4
      return Array(shot.bytes[(10 * rowBytes)..<(80 * rowBytes)])
    }
    let plain = band(try h.stack.pixelShot())
    try drag(h, TitleZone.title, from: 0, to: 5)
    let focused = band(try h.stack.pixelShot())
    XCTAssertNotEqual(focused, plain, "選択の地が描かれる")

    h.stack.place.updateFocus(false)
    let unfocused = band(try h.stack.pixelShot())
    XCTAssertNotEqual(unfocused, focused, "焦点が外れると選択の地の色が変わる")
    XCTAssertNotEqual(unfocused, plain, "焦点が外れても選択の地自体は残る")
  }

  /// 高さの変わらない絵の描き直しは、絵の材料だけを更新して区画の列を置き直さず、高さが変われば区画の列と下の区画位置を更新する。
  func testRedrawingAPictureOfTheSameHeightKeepsTheSectionList() throws {
    let h = try hosted()
    let bufferAddress = {
      h.stack.place.box.read { $0.sections.withUnsafeBufferPointer(\.baseAddress) }
    }
    let initialAddress = bufferAddress()
    let before = try h.stack.pixelShot()
    h.lead.hovered = true
    h.stack.redrawZone(h.lead)
    h.stack.flush()
    XCTAssertEqual(bufferAddress(), initialAddress, "高さが同じ描き直しは区画の列を置き直さない")
    XCTAssertEqual(h.stack.geometry.top(1), 100, accuracy: 0.001)
    XCTAssertNotEqual(try h.stack.pixelShot().bytes, before.bytes, "絵の描画自体は更新される")

    h.lead.showsBody = false
    h.stack.redrawZone(h.lead)
    h.stack.flush()
    XCTAssertEqual(h.stack.geometry.top(1), 60, accuracy: 0.001, "高さが変われば下の区画の位置が詰まる")
    let updatedHeight: Double? = h.stack.place.box.read { material in
      if case .picture(let h)? = material.sections.first?.body { h } else { nil }
    }
    XCTAssertEqual(updatedHeight, 60, "区画の列も新しい高さで更新される")
  }

  /// 見出しの選べる文を選んだままスクロールして見出しが近くの区画から外れると、選択が解けて主が面へ戻る。
  func testHeaderTextSelectionDropsWhenHeaderLeavesNearby() throws {
    let h = try hosted()
    let header = HeaderTextZone()
    h.stack.setSections(
      [
        StackSection(
          id: "h", header: StackSection.Header(zone: header, height: 36),
          body: .space(estimatedHeight: 100)),
        StackSection(id: "gap", body: .space(estimatedHeight: 3000)),
        StackSection(id: "a", body: .surface(h.a.surface)),
      ], layout: StackLayout())
    h.stack.keySurface = h.a.surface
    h.stack.scroll(toSection: "h")
    h.stack.flush()

    try mouse(h, .leftMouseDown, at: point(h, in: header, HeaderTextZone.id, 0))
    try mouse(h, .leftMouseDragged, at: point(h, in: header, HeaderTextZone.id, 6))
    try mouse(h, .leftMouseUp, at: point(h, in: header, HeaderTextZone.id, 6))
    XCTAssertEqual(copyString(h), "Header", "前提: 見出しの文を選んでいる")

    h.stack.scroll(toSection: "a")
    h.stack.flush()
    XCTExpectFailure("既知の不具合: paintHeaders が nearby 外の見出しを捨てる際に選択を解除しないため幽霊選択が残る") {
      XCTAssertTrue(h.a.surface.focused, "見出しが nearby から外れたら主が面へ戻る")
      h.stack.place.view.insertText("Z")
      XCTAssertTrue(text(h.a.document).hasPrefix("Z"), "本文へ打鍵が戻る")
    }
  }
}

/// 題と説明の 2 つの選べる文と、重なる押せる場所を持つ絵（高さ 100。説明を隠せば高さ 60）。
@MainActor
private final class TitleZone: SurfaceZone {
  static let title: AnyHashable = "title"
  static let body: AnyHashable = "body"
  static let bodyText = "A description of the change"
  static let overlapPoint = CGPoint(x: 310, y: 20)
  var hovered = false
  var showsBody = true

  func picture(width: CGFloat) -> ZonePicture {
    var texts = [
      ZoneText.laid(
        Self.title, ThreadZone.content("Spell request"), origin: CGPoint(x: 10, y: 24)),
      ZoneText.laid("under", ThreadZone.content("UnderButton"), origin: CGPoint(x: 300, y: 24)),
    ]
    if showsBody {
      texts.append(
        ZoneText.laid(Self.body, ThreadZone.content(Self.bodyText), origin: CGPoint(x: 10, y: 60)))
    }
    let mark = ZoneBox(
      frame: CGRect(x: 600, y: 4, width: 20, height: 20),
      fill: hovered ? NSColor.white : NSColor.gray)
    let button = ZoneButton(id: "btn", frame: CGRect(x: 295, y: 4, width: 80, height: 28))
    return ZonePicture.single(
      height: showsBody ? 100 : 60, elements: [.box(mark), .button(button)], texts: texts)
  }

  func zone(_ event: ZoneEvent) {}
}

@MainActor
private final class HeaderTextZone: SurfaceZone {
  static let id: AnyHashable = "headerText"

  func picture(width: CGFloat) -> ZonePicture {
    ZonePicture.single(
      height: 36, elements: [],
      texts: [
        ZoneText.laid(Self.id, ThreadZone.content("HeaderPath"), origin: CGPoint(x: 10, y: 24))
      ])
  }

  func zone(_ event: ZoneEvent) {}
}
