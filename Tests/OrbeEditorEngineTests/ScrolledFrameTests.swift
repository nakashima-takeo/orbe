import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class ScrolledFrameTests: EngineTestCase {
  private nonisolated static let background = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)

  private static let baseline =
    (0..<40).map { "let value\($0) = \($0)  // " }
    .joined(separator: "\n") + "\n"
  private static let text: String = {
    var lines = baseline.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    lines[2] = "let changed2 = [\"a\", \"b\"]  // " + String(repeating: "x", count: 120)
    lines[3] = "let changed3 = 3.14"
    lines.remove(at: 7)
    lines.insert(contentsOf: ["// added 1", "// added 2"], at: 10)
    return lines.joined(separator: "\n")
  }()

  private func openMarked(wraps: Bool = true) throws -> Opened {
    let opened = try open(Self.text, size: CGSize(width: 500, height: 300), wraps: wraps)
    opened.document.baseline = Self.baseline
    XCTAssertTrue(opened.document.waitUntilCaughtUp())
    XCTAssertFalse(opened.surface.drawn.marks.bars.isEmpty, "前提: 印が届いている")
    return opened
  }

  private func shoot(_ opened: Opened) throws -> Shot {
    let id = opened.surface.placed.id
    opened.surface.flush()
    let image = try XCTUnwrap(
      RenderThread.shared.performAndWait {
        Transfer(value: $0.snapshot(id, at: CACurrentMediaTime(), background: Self.background))
      }.value)
    let config = opened.surface.config
    return Shot(
      bytes: GlyphPixelTests.pixels(image), width: image.width, height: image.height,
      top: Int((config.topInset * 2).rounded()),
      column: Int((config.columnWidth(lineCount: opened.document.text.lineCount) * 2).rounded()),
      right: Int((opened.surface.surfaceLayout.text.maxX * 2).rounded()))
  }

  func testVerticalScrollMovesTextNumbersAndMarksTogether() throws {
    let opened = try openMarked()
    let before = try shoot(opened)
    opened.surface.scroll(toFirstLine: 1.5)
    let after = try shoot(opened)
    let shift = 27 * 2
    let region = after.pixels(x: 0..<after.right - 24, y: 12..<after.height - shift)
    XCTAssertGreaterThan(region.ink(in: after), 1_000, "前提: 字と印が描かれている")
    let worst = region.worstDifference(after, before, dx: 0, dy: shift)
    XCTAssertEqual(worst, 0, "送った量だけ 3 つがそろって動く")
  }

  func testHorizontalScrollMovesOnlyTheText() throws {
    let opened = try openMarked(wraps: false)
    let before = try shoot(opened)
    opened.surface.placed.scroll(ScrollInput(timestamp: 0, delta: SIMD2(-3, 0), precise: false))
    XCTAssertEqual(
      opened.surface.hiddenColumns * opened.surface.config.cell, 30, accuracy: 1e-6)
    let after = try shoot(opened)
    let shift = 30 * 2
    let gutter = after.pixels(x: 0..<after.column, y: after.top..<after.height)
    XCTAssertGreaterThan(gutter.ink(in: after), 200, "前提: 行番号と印が描かれている")
    XCTAssertEqual(gutter.worstDifference(after, before, dx: 0, dy: 0), 0, "行番号の列は動かない")
    let body = after.pixels(x: after.column..<after.right - shift, y: after.top..<after.height)
    XCTAssertGreaterThan(body.ink(in: after), 1_000)
    XCTAssertEqual(body.worstDifference(after, before, dx: shift, dy: 0), 0, "本文は送った量だけ動く")
  }
}

private struct Shot {
  let bytes: [UInt8]
  let width: Int
  let height: Int
  let top: Int
  let column: Int
  let right: Int

  func pixels(x: Range<Int>, y: Range<Int>) -> Region { Region(x: x, y: y) }

  func rgb(_ x: Int, _ y: Int) -> [Int] {
    let i = (y * width + x) * 4
    return [Int(bytes[i + 2]), Int(bytes[i + 1]), Int(bytes[i])]
  }
}

private struct Region {
  let x: Range<Int>
  let y: Range<Int>

  func ink(in shot: Shot) -> Int {
    var count = 0
    for py in y {
      for px in x where shot.rgb(px, py).contains(where: { $0 != 0 }) { count += 1 }
    }
    return count
  }

  func worstDifference(_ a: Shot, _ b: Shot, dx: Int, dy: Int) -> Int {
    var worst = 0
    for py in y {
      for px in x {
        let p = a.rgb(px, py)
        let q = b.rgb(px + dx, py + dy)
        worst = max(worst, zip(p, q).map { abs($0 - $1) }.max()!)
      }
    }
    return worst
  }
}
