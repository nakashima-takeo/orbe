import AppKit
import Metal
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 文書の形の面の並びに載せた面が、面自身の置き場に載せた面と画素で同じ絵を描く。
@MainActor
final class SurfaceDocumentShapeTests: EngineTestCase {
  private let size = CGSize(width: 800, height: 300)

  private func code(_ count: Int, width: Int = 10) -> String {
    (0..<count).map { "let value\($0) = \"\(String(repeating: "x", count: width))\" // note" }
      .joined(separator: "\n") + "\n"
  }

  func testTopMatches() throws {
    try assertSame(code(200))
  }

  func testTopMatchesWithoutMinimap() throws {
    try assertSame(code(200), minimap: false)
  }

  func testMiddleMatches() throws {
    try assertSame(code(200)) { surface, _ in surface.scroll(to: RowPosition(line: 80)) }
  }

  func testMiddleMatchesWithoutMinimap() throws {
    try assertSame(code(200), minimap: false) { surface, _ in
      surface.scroll(to: RowPosition(line: 80))
    }
  }

  func testEndMatches() throws {
    try assertSame(code(200)) { surface, stack in
      if let stack {
        stack.scrollToDocumentEdge(end: true)
      } else {
        surface.scrollToDocumentEdge(end: true)
      }
    }
  }

  func testLastLineAtTopMatches() throws {
    try assertSame(code(200)) { surface, _ in surface.scroll(to: RowPosition(line: 199)) }
  }

  func testWrappedMiddleMatches() throws {
    try assertSame(code(200, width: 160)) { surface, _ in
      surface.scroll(to: RowPosition(line: 40))
    }
  }

  func testUnwrappedSidewaysMatches() throws {
    try assertSame(code(200, width: 160), wraps: false) { surface, _ in
      surface.scroll(to: RowPosition(line: 40))
      surface.scroll(toX: 300)
      XCTAssertGreaterThan(surface.scrollPosition.x, 0, "前提: 横へ送れる")
    }
  }

  func testUnwrappedSidewaysMatchesWithoutMinimap() throws {
    try assertSame(code(200, width: 160), wraps: false, minimap: false) { surface, _ in
      surface.scroll(to: RowPosition(line: 40))
      surface.scroll(toX: 300)
      XCTAssertGreaterThan(surface.scrollPosition.x, 0, "前提: 横へ送れる")
    }
  }

  func testPullingPastTopMatches() throws {
    try assertSame(code(200)) { surface, stack in
      self.pull(stack?.place ?? surface.place, by: 80)
    }
  }

  func testPullingPastEndMatches() throws {
    try assertSame(code(40)) { surface, stack in
      if let stack {
        stack.scrollToDocumentEdge(end: true)
      } else {
        surface.scrollToDocumentEdge(end: true)
      }
      (stack?.place ?? surface.place).flush()
      self.pull(stack?.place ?? surface.place, by: -2000)
    }
  }

  func testMatchesAfterResizing() throws {
    try assertSame(code(200, width: 60), resized: CGSize(width: 520, height: 260)) { surface, _ in
      surface.scroll(to: RowPosition(line: 60))
    }
  }

  // MARK: - 足場

  /// 指でつかんだまま、縦に `delta` 引く。
  private func pull(_ place: SurfacePlace, by delta: Double) {
    let now = CACurrentMediaTime()
    place.scroll(ScrollInput(timestamp: now, delta: .zero, precise: true, phase: .began))
    place.scroll(
      ScrollInput(timestamp: now + 0.01, delta: SIMD2(0, delta), precise: true, phase: .changed))
  }

  /// 本文 `text` の面を、面自身の置き場で撮り、文書の形の並びへ載せて同じ操作をして撮り、2 枚が画素で一致する。
  /// `resized` を渡せば、どちらも一度その大きさにしてから元の大きさへ戻して撮る。
  private func assertSame(
    _ text: String, wraps: Bool = true, minimap: Bool = true, resized: CGSize? = nil,
    file: StaticString = #filePath, line: UInt = #line,
    _ act: @escaping (MetalTextSurface, MetalSurfaceStack?) -> Void = { _, _ in }
  ) throws {
    let opened = try open(text, size: size, wraps: wraps)
    let surface = opened.surface
    // 窓に無い view の外観の変化は届かないので、面自身の置き場の外観（dark）で解き直す（並びへ移すときは解き直る）。
    surface.appearanceDidChange()
    surface.setPresentation(SurfacePresentation(showsMinimap: minimap), rows: SurfaceRows())
    if let resized {
      surface.viewStateDidChange(size: resized, scale: 2, visible: false)
      surface.viewStateDidChange(size: size, scale: 2, visible: false)
    }
    let time = CACurrentMediaTime() + 30
    // 1 コマ描いて最も長い行を測ってから動かし、動かした後も 1 コマ描いて測り直してから撮る。
    _ = try shot(surface.place, at: time)
    act(surface, nil)
    _ = try shot(surface.place, at: time)
    let own = try shot(surface.place, at: time)

    let stack = MetalSurfaceStack(style: surface.style, overview: .document)
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: resized ?? size, scale: 2, space: FrameMaterial.defaultSpace, visible: false)
    stack.setSections([StackSection(id: 0, body: .surface(surface))], layout: StackLayout())
    if resized != nil {
      stack.viewStateDidChange(
        size: size, scale: 2, space: FrameMaterial.defaultSpace, visible: false)
    }
    _ = try shot(stack.place, at: time)
    act(surface, stack)
    _ = try shot(stack.place, at: time)
    let stacked = try shot(stack.place, at: time)
    withExtendedLifetime(stack) {}

    XCTAssertEqual(own.width, stacked.width, file: file, line: line)
    XCTAssertEqual(own.height, stacked.height, file: file, line: line)
    let differing = own.bytes.indices.filter {
      $0 < stacked.bytes.count && own.bytes[$0] != stacked.bytes[$0]
    }
    guard let first = differing.first else { return }
    let pixel = first / 4
    XCTFail(
      "違う値 \(differing.count) 個（最初は x \(pixel % own.width)・y \(pixel / own.width) px）",
      file: file, line: line)
  }

  /// 置き場 `place` を出して、時刻 `time` のコマを黒い地に撮る。
  private func shot(_ place: SurfacePlace, at time: Double) throws -> PixelShot {
    place.flush()
    let id = place.id
    let image = try XCTUnwrap(
      RenderThread.shared.performAndWait {
        Transfer(
          value: $0.snapshot(
            id, at: time, background: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)))
      }
      .value)
    return PixelShot(bytes: GlyphPixelTests.pixels(image), width: image.width, height: image.height)
  }
}
