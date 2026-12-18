import AppKit
import Metal
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 面の並び——区画を上から隙間なく積み、1 本のスクロールで一緒に動かし、1 枚に描く。
@MainActor
final class SurfaceStackTests: EngineTestCase {
  /// 行の高さ（見本の見え方）。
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

  /// 並びから外した面は、どの置き場にも載らず（描かれず）、見えている範囲が空になる。
  func testRemovedSurfaceIsPlacedNowhere() throws {
    let stacked = try makeStack()
    let (stack, a) = (stacked.stack, stacked.a)
    XCTAssertGreaterThan(a.surface.viewport.visibleLines, 0, "前提: 載っている面は見えている")
    stack.setSections([], layout: StackLayout())
    XCTAssertNil(a.surface.place)
    XCTAssertEqual(a.surface.viewport, .empty)
  }

  func testSpaceKeepsTheLastHeightOfItsSection() throws {
    let stacked = try makeStack()
    let (stack, a, b) = (stacked.stack, stacked.a, stacked.b)
    stack.setSections(
      [
        StackSection(id: "a", body: .space(estimatedHeight: 500)),
        StackSection(id: "gap", body: .space(estimatedHeight: 50)),
        StackSection(id: "b", body: .surface(b.surface)),
      ], layout: StackLayout())
    let shot = try stack.pixelShot()
    XCTAssertTrue(shot.rowHasInk(3 * line + 50 + 9), "空きにした区画は、面の最後の高さを保つ")
    XCTAssertFalse(shot.rowHasInk(9))
    withExtendedLifetime(a) {}
  }

  /// 並びから外している間に並びの外観が変われば、載せ直した面は今の外観の色で描かれる（載ったまま外観の変化を受けた同じ本文の
  /// 面と同じ絵になる）。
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

  /// 載ったままの並びの倍率が変われば、区画の上端を今の倍率の画素で数え直す——画素の数への丸めが倍率で変わる高さの絵の区画を
  /// 並べて描いた後に倍率を変えても、最初からその倍率で作った並びと同じ絵になる。
  func testAStackDrawnAgainAtANewScaleMatchesOneBuiltAtThatScale() throws {
    let size = CGSize(width: 200, height: 200)
    let colors = [
      NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1),
      NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1),
    ]
    func pictures(scale: CGFloat) -> MetalSurfaceStack {
      let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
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

  // MARK: - 足場

  /// 撮った絵の、縦の範囲 `y`（pt）の左半分の画素。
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

/// 並びと、区画 0 と区画 2 に載せた面（区画 1 は高さ 50 の空き）。
struct Stacked {
  let stack: MetalSurfaceStack
  let a: EngineTestCase.Opened
  let b: EngineTestCase.Opened
}

@MainActor
extension EngineTestCase {
  /// 本文 `a` の面・高さ 50 の空き・本文 `b` の面を、幅 800・高さ `height` の並びに積む（面は `wraps` なら折り返し、
  /// `style` を渡せばその見た目で描く）。
  func makeStack(
    a: String, b: String, height: Double, wraps: Bool = true, style: TextSurfaceStyle? = nil
  ) throws -> Stacked {
    let a = try openForStack(a, wraps: wraps, style: style)
    let b = try openForStack(b, wraps: wraps, style: style)
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.view.appearance = NSAppearance(named: .darkAqua)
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

  /// 面 `left` と `right` を、左右の面の区画 1 つの並び（左右の面とも幅 `size.width`、高さ `size.height`）に載せる——2 面は
  /// 互いの相手になり（左が先に結んだ面）、キーの行き先は右の面。並びはテストの終わりまで持つ。
  @discardableResult
  func stackPair(_ left: MetalTextSurface, _ right: MetalTextSurface, size: CGSize)
    -> MetalSurfaceStack
  {
    left.leaveDocumentStack()
    right.leaveDocumentStack()
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.view.appearance = NSAppearance(named: .darkAqua)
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

  /// 本文 `text` の面を、並びに載せられる構成（ミニマップを出さない）で、並びに載せずに開く。
  func openForStack(_ text: String, wraps: Bool = true, style: TextSurfaceStyle? = nil) throws
    -> Opened
  {
    let opened = try open(text, style: style, wraps: wraps, placed: false)
    opened.surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
    return opened
  }
}

extension MetalSurfaceStack {
  /// 出す前の状態を出す。
  func flush() { place.flush() }

  /// 出す前の状態を出し、黒い地に今のコマを描いて撮る。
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

  /// 並びの今の位置。
  var position: SIMD2<Double> { place.scroll.peek(at: CACurrentMediaTime()).position }
}

extension PixelShot {
  /// 縦の位置 `y`（pt）の横 1 列のどこかに地から離れた色があるか。
  func rowHasInk(_ y: Double) -> Bool {
    stride(from: 0.0, to: Double(width) / 2, by: 0.5).contains { hasInk(CGFloat($0), CGFloat(y)) }
  }
}
