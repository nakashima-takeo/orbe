import AppKit
import Metal
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceStackTests: EngineTestCase {
  private let line = 18.0

  func testSectionsStackInOrderWithoutGaps() throws {
    let stacked = try makeStack()
    let (stack, a, b) = (stacked.stack, stacked.a, stacked.b)
    let shot = try stack.pixelShot()
    XCTAssertTrue(shot.rowHasInk(9), "区画 0 の面の 1 行目（並びの上端から。上端の余白は無い）")
    XCTAssertTrue(shot.rowHasInk(2 * line + 9), "区画 0 の面の 3 行目")
    for y in stride(from: 3 * line + 2, to: 3 * line + 48, by: 4) {
      XCTAssertFalse(shot.rowHasInk(y), "区画 1 の空き（高さ 50）には何も描かない: y=\(y)")
    }
    XCTAssertTrue(shot.rowHasInk(3 * line + 50 + 9), "区画 2 の面は空きのすぐ下から")
    XCTAssertTrue(shot.rowHasInk(3 * line + 50 + line + 9), "区画 2 の面の 2 行目")
    XCTAssertFalse(shot.rowHasInk(3 * line + 50 + 2 * line + 9), "区画 2 の面の下は空く")
    withExtendedLifetime((a, b)) {}
  }

  func testPositionMovesEverySectionTogether() throws {
    let stacked = try makeStack()
    let (stack, a, b) = (stacked.stack, stacked.a, stacked.b)
    stack.flush()
    stack.place.scroll.commit(
      ScrollBox.Commit(material: nil, remeasure: nil, limits: nil, position: SIMD2(0, 30)))
    let shot = try stack.pixelShot()
    XCTAssertTrue(shot.rowHasInk(3 * line - 30 - 9), "区画 0 の面の 3 行目が 30pt 上に")
    XCTAssertFalse(shot.rowHasInk(3 * line + 50 - 30 - 4), "空きも一緒に動く")
    XCTAssertTrue(shot.rowHasInk(3 * line + 50 - 30 + 9), "区画 2 の面の 1 行目が 30pt 上に")
    XCTAssertEqual(a.surface.scrollPosition.y, 30, accuracy: 0.001, "面の中の位置は並びの位置 − 区画の上端")
    XCTAssertEqual(b.surface.scrollPosition.y, 30 - (3 * line + 50), accuracy: 0.001)
  }

  func testRemovedSurfaceIsPlacedNowhere() throws {
    let stacked = try makeStack()
    let (stack, a) = (stacked.stack, stacked.a)
    XCTAssertGreaterThan(a.surface.viewport.visibleLines, 0, "前提: 載っている面は見えている")
    stack.setSections([], layout: StackLayout())
    XCTAssertNil(a.surface.place)
    XCTAssertEqual(a.surface.viewport, .empty)
  }

  func testASurfaceMountedAgainDrawsInTheStacksCurrentAppearance() throws {
    let text = "value value value"
    var style = Self.style()
    style.textColor = NSColor(name: nil) {
      $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .black
    }
    let stacked = try makeStack(a: text, b: text, height: 200, style: style)
    let (stack, a, b) = (stacked.stack, stacked.a, stacked.b)
    let bTop = try XCTUnwrap(stack.top(of: b.surface))
    let line = line
    let firstLine = { (shot: PixelShot, top: Double) in
      Self.leftHalf(of: shot, y: top..<(top + line))
    }
    let dark = firstLine(try stack.pixelShot(), 0)
    let sections = { (body: StackSection.Body) in
      [
        StackSection(id: "a", body: body),
        StackSection(id: "gap", body: .space(estimatedHeight: 50)),
        StackSection(id: "b", body: .surface(b.surface)),
      ]
    }
    stack.setSections(sections(.space(estimatedHeight: line)), layout: StackLayout())
    stack.flush()
    stack.view.appearance = NSAppearance(named: .aqua)
    stack.setSections(sections(.surface(a.surface)), layout: StackLayout())
    let shot = try stack.pixelShot()
    XCTAssertNotEqual(firstLine(shot, bTop), dark, "前提: 載ったままの面は外観の変化で色が変わる")
    XCTAssertEqual(firstLine(shot, 0), firstLine(shot, bTop))
  }

  func testAStackDrawnAgainAtANewScaleMatchesOneBuiltAtThatScale() throws {
    let size = CGSize(width: 200, height: 200)
    let colors = [
      NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1),
      NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1),
    ]
    func pictures(scale: CGFloat) -> MetalSurfaceStack {
      let stack = makeSurfaceStack()
      stack.viewStateDidChange(
        size: size, scale: scale, space: FrameMaterial.defaultSpace, visible: false)
      stack.setSections(
        (0..<12).map {
          StackSection(id: "p\($0)", body: .picture(BoxZone(height: 10.25, color: colors[$0 % 2])))
        }, layout: StackLayout())
      stack.flush()
      addTeardownBlock { @MainActor in stack.close() }
      return stack
    }
    let changed = pictures(scale: 2)
    XCTAssertEqual(try changed.pixelShot().width, 400, "前提: 倍率 2 で一度描いた")
    changed.viewStateDidChange(
      size: size, scale: 1, space: FrameMaterial.defaultSpace, visible: false)
    let shot = try changed.pixelShot()
    let fresh = try pictures(scale: 1).pixelShot()
    XCTAssertEqual(shot.width, fresh.width)
    XCTAssertEqual(shot.bytes, fresh.bytes)
  }

  func testSurfaceStackPropagatesInjectedPasteboardAndHarnessIsolatesIt() throws {
    let custom = makeIsolatedPasteboard()
    let injected = try XCTUnwrap(
      makeMetalSurfaceStack(style: Self.style(), overview: .document, pasteboard: custom)
        as? MetalSurfaceStack)
    addTeardownBlock { @MainActor in injected.close() }
    XCTAssertTrue(
      injected.place.view.pasteboard === custom, "注入した pasteboard が MetalTextView へ伝播する")

    let opened = try open("hello\n")
    XCTAssertNotEqual(
      opened.stack.place.view.pasteboard.name, NSPasteboard.general.name,
      "テスト足場の MetalTextView は NSPasteboard.general を使わない")
    opened.surface.selectedRange = NSRange(location: 0, length: 5)
    opened.surface.placed.view.copy(nil)
    XCTAssertEqual(opened.stack.pasteboard.string(forType: .string), "hello")
    let reused = privatePasteboard(opened)
    XCTAssertTrue(
      reused === opened.stack.pasteboard, "privatePasteboard は stack の隔離 pasteboard を再利用する")
    XCTAssertTrue(reused === opened.surface.placed.view.pasteboard)
    XCTAssertNil(reused.string(forType: .string), "再利用前に内容を消す")
  }

  private static func leftHalf(of shot: PixelShot, y: Range<Double>) -> [UInt8] {
    let rowBytes = shot.width * 4
    let rows = Int(y.lowerBound * 2)..<Int(y.upperBound * 2)
    return rows.flatMap { (row: Int) -> ArraySlice<UInt8> in
      shot.bytes[(row * rowBytes)..<(row * rowBytes + rowBytes / 2)]
    }
  }

  private func makeStack() throws -> Stacked {
    try makeStack(a: "let a = 1\nlet b = 2\nlet c = 3", b: "let x = 1\nlet y = 2", height: 600)
  }
}

struct Stacked {
  let stack: MetalSurfaceStack
  let a: EngineTestCase.Opened
  let b: EngineTestCase.Opened
}

@MainActor
extension EngineTestCase {
  func makeStack(
    a: String, b: String, height: Double, wraps: Bool = true, style: TextSurfaceStyle? = nil
  ) throws -> Stacked {
    let a = try openForStack(a, wraps: wraps, style: style)
    let b = try openForStack(b, wraps: wraps, style: style)
    let stack = makeSurfaceStack()
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: height), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.setSections(
      [
        StackSection(id: "a", body: .surface(a.surface)),
        StackSection(id: "gap", body: .space(estimatedHeight: 50)),
        StackSection(id: "b", body: .surface(b.surface)),
      ], layout: StackLayout())
    stack.flush()
    return Stacked(stack: stack, a: a, b: b)
  }

  @discardableResult
  func stackPair(_ left: MetalTextSurface, _ right: MetalTextSurface, size: CGSize)
    -> MetalSurfaceStack
  {
    left.leaveDocumentStack()
    right.leaveDocumentStack()
    let stack = makeSurfaceStack()
    stack.viewStateDidChange(
      size: CGSize(width: size.width * 2 + 1, height: size.height), scale: 2,
      space: FrameMaterial.defaultSpace, visible: false)
    stack.setSections(
      [StackSection(id: "pair", body: .pair(left: left, right: right))],
      layout: StackLayout(leftWidth: size.width))
    stack.keySurface = right
    stack.flush()
    addTeardownBlock { @MainActor in withExtendedLifetime(stack) {} }
    return stack
  }

  func openForStack(_ text: String, wraps: Bool = true, style: TextSurfaceStyle? = nil) throws
    -> Opened
  {
    let opened = try open(text, style: style, wraps: wraps, placed: false)
    opened.surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
    return opened
  }
}

extension MetalSurfaceStack {
  func flush() { place.flush() }

  func pixelShot() throws -> PixelShot {
    let id = place.id
    flush()
    let image = try XCTUnwrap(
      RenderThread.shared.performAndWait {
        Transfer(
          value: $0.snapshot(
            id, at: CACurrentMediaTime(),
            background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)))
      }
      .value)
    return PixelShot(bytes: GlyphPixelTests.pixels(image), width: image.width, height: image.height)
  }

  var position: SIMD2<Double> { place.scroll.peek(at: CACurrentMediaTime()).position }
}

extension PixelShot {
  func rowHasInk(_ y: Double) -> Bool {
    stride(from: 0.0, to: Double(width) / 2, by: 0.5).contains { hasInk(CGFloat($0), CGFloat(y)) }
  }
}
