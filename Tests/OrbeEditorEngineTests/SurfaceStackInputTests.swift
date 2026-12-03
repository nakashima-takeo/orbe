import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 面の並びの入力——点を持つ出来事は点の下の面へ、キーと IME はキーの行き先の面へ届く。並びは、30 行の面（高さ 540）・
/// 高さ 50 の空き・40 行の面（上端 590）で、見えている高さは 800。
@MainActor
final class SurfaceStackInputTests: EngineTestCase {
  private let topB = 590.0

  private func hostedStack() throws -> Stacked {
    let s = try makeStack(
      a: (0..<30).map { "let a\($0) = \($0)" }.joined(separator: "\n"),
      b: (0..<40).map { "let b\($0) = \($0)" }.joined(separator: "\n"), height: 800)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 800, height: 800), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = s.stack.view
    window.makeFirstResponder(s.stack.responder)
    // 出さない窓は key にならないので、焦点は手で渡す。
    s.stack.place.updateFocus(true)
    s.stack.flush()
    addTeardownBlock { @MainActor in window.contentView = nil }
    return s
  }

  /// 区画の上端 `top` の面 `opened` の行・桁（半角）の点（並びの view の座標）。
  private func point(_ s: Stacked, _ opened: Opened, top: Double, row: Int, column: CGFloat)
    -> CGPoint
  {
    let config = opened.surface.config
    let gutter = config.columnWidth(lineCount: opened.document.text.lineCount)
    let x: CGFloat = gutter + (column + 0.3) * config.cell
    let surfaceTop = CGFloat(top - s.stack.position.y)
    let y: CGFloat = surfaceTop + (CGFloat(row) + 0.5) * config.lineHeight
    return CGPoint(x: x, y: y)
  }

  private func click(_ s: Stacked, at point: CGPoint) throws {
    let view = s.stack.place.view
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(
        NSEvent.mouseEvent(
          with: type, location: view.convert(point, to: nil), modifierFlags: [],
          timestamp: CACurrentMediaTime(), windowNumber: view.window?.windowNumber ?? 0,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
    }
  }

  func testPressingASurfaceMakesItTheKeySurfaceAndTypingReachesIt() throws {
    let s = try hostedStack()
    XCTAssertNil(s.stack.place.view.inputContext, "キーの行き先が無い間は入力の文脈を持たない")
    try click(s, at: point(s, s.b, top: topB, row: 2, column: 0))
    XCTAssertNotNil(s.stack.place.view.inputContext, "字を打てる行き先では入力の文脈を持つ")
    XCTAssertTrue(s.stack.keySurfaceIfMounted === s.b.surface)
    XCTAssertTrue(s.b.surface.focused)
    XCTAssertFalse(s.a.surface.focused)
    s.stack.place.view.insertText("Z")
    XCTAssertTrue(text(s.b.document).hasPrefix("let b0 = 0\nlet b1 = 1\nZlet b2"), "押した面の文書が変わる")
    XCTAssertTrue(text(s.a.document).hasPrefix("let a0 = 0\nlet a1 = 1\nlet a2"))
    try click(s, at: point(s, s.a, top: 0, row: 0, column: 0))
    XCTAssertTrue(s.stack.keySurfaceIfMounted === s.a.surface, "別の面を押せば移る")
    XCTAssertFalse(s.b.surface.focused)
  }

  func testPressingAnotherSurfaceCommitsTheComposition() throws {
    let s = try hostedStack()
    try click(s, at: point(s, s.b, top: topB, row: 0, column: 0))
    let view = s.stack.place.view
    view.setMarkedText(
      "か", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    XCTAssertTrue(view.hasMarkedText())
    try click(s, at: point(s, s.a, top: 0, row: 0, column: 0))
    XCTAssertFalse(view.hasMarkedText(), "キーの行き先が移る前に変換を確定する")
    XCTAssertTrue(text(s.b.document).hasPrefix("かlet b0"))
    XCTAssertTrue(text(s.a.document).hasPrefix("let a0"))
  }

  func testReadOnlySurfaceIgnoresTypingAndHasNoInputContext() throws {
    let s = try hostedStack()
    s.b.surface.isEditable = false
    try click(s, at: point(s, s.b, top: topB, row: 0, column: 0))
    XCTAssertNil(s.stack.place.view.inputContext, "字を打てない行き先では入力の文脈を持たない")
    s.stack.place.view.insertText("Z")
    XCTAssertTrue(text(s.b.document).hasPrefix("let b0"))
  }

  func testScrollKeysMoveTheStackWithoutAKeySurface() throws {
    let s = try hostedStack()
    XCTAssertNil(s.stack.keySurfaceIfMounted)
    let view = s.stack.place.view
    view.scrollPageDown(nil)
    s.stack.flush()
    XCTAssertEqual(s.stack.position.y, 800 - 18, accuracy: 0.001)
    view.scrollToEndOfDocument(nil)
    s.stack.flush()
    XCTAssertEqual(s.stack.position.y, topB + 40 * 18 - 800, accuracy: 0.001)
    view.scrollToBeginningOfDocument(nil)
    s.stack.flush()
    XCTAssertEqual(s.stack.position.y, 0, accuracy: 0.001)
  }

  func testCharacterPositionsAnswerInTheKeySurfacesPlace() throws {
    let s = try hostedStack()
    try click(s, at: point(s, s.b, top: topB, row: 0, column: 0))
    s.stack.place.scroll.commit(
      ScrollBox.Commit(material: nil, remeasure: nil, limits: nil, position: SIMD2(0, 300)))
    let view = s.stack.place.view
    let window = try XCTUnwrap(view.window)
    let screen = { (point: CGPoint) in
      window.convertPoint(toScreen: view.convert(point, to: nil))
    }
    XCTAssertEqual(
      view.characterIndex(for: screen(point(s, s.b, top: topB, row: 2, column: 1))),
      s.b.document.text.lineStart(2) + 1, "並びの中の面の位置で字を引く")
    let rect = view.firstRect(
      forCharacterRange: NSRange(location: s.b.document.text.lineStart(2) + 1, length: 1),
      actualRange: nil)
    XCTAssertTrue(
      rect.insetBy(dx: -0.5, dy: -0.5).contains(
        screen(point(s, s.b, top: topB, row: 2, column: 1))),
      "候補窓の位置に使う字の矩形は、並びの中の面に描いた字の位置にある")
    XCTAssertEqual(
      view.characterIndex(for: screen(point(s, s.a, top: 0, row: 25, column: 1))), NSNotFound,
      "キーの行き先でない面の上は答えない")
  }

  func testRemovingTheKeySurfaceLeavesNoKeySurface() throws {
    let s = try hostedStack()
    try click(s, at: point(s, s.b, top: topB, row: 0, column: 0))
    s.stack.setSections([StackSection(id: "a", body: .surface(s.a.surface))], layout: StackLayout())
    XCTAssertNil(s.stack.keySurfaceIfMounted)
    XCTAssertFalse(s.b.surface.focused)
  }
}
