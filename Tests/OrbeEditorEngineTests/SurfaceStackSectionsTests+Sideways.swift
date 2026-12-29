import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceStackSectionsTests {
  func testHorizontalThumbAppearsForALongUnwrappedLineAndScrollsTheStack() throws {
    let wrapped = try makeStack { a, b in
      [
        StackSection(id: "a", body: .surface(a.surface)),
        StackSection(id: "b", body: .surface(b.surface)),
      ]
    }
    _ = try wrapped.stack.pixelShot()
    XCTAssertNil(wrapped.stack.thumb(.horizontal), "折り返す面だけの並びには出ない")
    let long = try unwrapped(String(repeating: "x", count: 400) + "\n")
    let s = try makeStack { a, _ in
      [
        StackSection(id: "long", body: .surface(long.surface)),
        StackSection(id: "a", body: .surface(a.surface)),
      ]
    }
    _ = try s.stack.pixelShot()
    let thumb = try XCTUnwrap(s.stack.thumb(.horizontal)).rect
    XCTAssertEqual(thumb.maxY, 200, "横のつまみは下端")
    XCTAssertEqual(thumb.minX, 0, "位置が左端なら、つまみも左端")
    let start = CGPoint(x: thumb.midX, y: thumb.midY)
    guard case .thumb(.horizontal) = s.stack.hit(at: start) else {
      return XCTFail("横のつまみに当たる")
    }
    XCTAssertTrue(s.stack.mouseDown(mouseEvent(clickCount: 1), at: start))
    XCTAssertTrue(s.stack.mouseDragged(to: CGPoint(x: start.x + 100, y: start.y)))
    s.stack.flush()
    XCTAssertGreaterThan(s.stack.position.x, 0, "横のつまみを引くと並びが横に動く")
    XCTAssertEqual(s.stack.position.y, 0, "縦は動かない")
    XCTAssertTrue(s.stack.mouseUp(at: start))
  }

  func testRevealInAnUnwrappedSurfaceMovesTheStackSideways() throws {
    let s = try makeStack { a, _ in [StackSection(id: "a", body: .surface(a.surface))] }
    let long = try unwrapped(String(repeating: "x", count: 400) + "\n")
    s.stack.setSections(
      [
        StackSection(id: "a", body: .surface(s.a.surface)),
        StackSection(id: "long", body: .surface(long.surface)),
      ], layout: StackLayout())
    s.stack.flush()
    _ = try s.stack.pixelShot()
    XCTAssertEqual(s.stack.position.x, 0, "前提: 左端")
    let end = (long.surface.currentContent?.text.length ?? 1) - 1
    long.surface.reveal(NSRange(location: end, length: 0), policy: .minimal)
    s.stack.flush()
    _ = try s.stack.pixelShot()
    let shown = s.stack.place.scroll.peek(at: CACurrentMediaTime())
    XCTAssertGreaterThan(shown.position.x, 0, "行末を見せると並びが横に寄る")
    XCTAssertLessThan(
      shown.position.x, shown.limits.maximum.x, "最小限に寄せる（範囲の右端の余白までは送らない）")
    long.surface.reveal(NSRange(location: 0, length: 0), policy: .minimal)
    s.stack.flush()
    _ = try s.stack.pixelShot()
    XCTAssertEqual(s.stack.position.x, 0, "行頭を見せると左端へ戻る")
  }

  private func unwrapped(_ text: String) throws -> Opened {
    let opened = try open(text, wraps: false, placed: false)
    opened.surface.setPresentation(SurfacePresentation(showsMinimap: false), rows: SurfaceRows())
    return opened
  }
}
