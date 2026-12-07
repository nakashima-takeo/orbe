import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 面の並びを、なめらかにスクロールする。並びは、高さ 100 の絵・高さ 2000 の空き・40 行の面で、見えている高さは 600。壊れると、
/// スレッドへ移る途中で上の区画の高さが変わったときに着く位置がずれたり、指で触れても動きが止まらなかったりする。
@MainActor
final class SurfaceStackGlideTests: EngineTestCase {
  private let glide = ScrollGlide(
    duration: 0.24, control1: CGPoint(x: 0.2, y: 0), control2: CGPoint(x: 0, y: 1))

  private struct Glided {
    let stack: MetalSurfaceStack
    let lead: BoxZone
    let b: Opened
  }

  private func makeStack() throws -> Glided {
    let b = try openForStack((0..<40).map { "let b\($0) = \($0)" }.joined(separator: "\n"))
    let lead = BoxZone(height: 100)
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.setSections(
      [
        StackSection(id: "lead", body: .picture(lead)),
        StackSection(id: "gap", body: .space(estimatedHeight: 2000)),
        StackSection(id: "b", body: .surface(b.surface)),
      ], layout: StackLayout())
    stack.flush()
    return Glided(stack: stack, lead: lead, b: b)
  }

  /// 区画の頭へなめらかにスクロールすると、遠ければ手前 1 画面まで寄せてからスクロールし、時間が経てば区画の頭に着く。
  func testSmoothScrollToSectionGlidesToItsTop() throws {
    let stack = try makeStack().stack
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    let now = CACurrentMediaTime()
    XCTAssertTrue(stack.place.scroll.isGliding(at: now))
    XCTAssertEqual(stack.position.y, 2100 - 600, accuracy: 30, "手前 1 画面まで寄せてからスクロールする")
    XCTAssertEqual(stack.place.scroll.peek(at: now + 1).position.y, 2100, accuracy: 0.001)
  }

  /// スクロールしている途中に上の区画の高さが変わっても、目的地は同じ区画の頭を指したまま。
  func testGlideFollowsTheTargetSectionWhenSectionsAboveResize() throws {
    let glided = try makeStack()
    let (stack, lead) = (glided.stack, glided.lead)
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    lead.height = 400
    stack.redrawZone(lead)
    stack.flush()
    XCTAssertTrue(stack.place.scroll.isGliding(at: CACurrentMediaTime()), "動きは続く")
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, 2400, accuracy: 0.001)
  }

  /// 利用者のスクロールで動きは止まり、目的地を捨てる（その後の高さの変化でスクロールし直さない）。
  func testUserScrollStopsTheGlide() throws {
    let glided = try makeStack()
    let (stack, lead) = (glided.stack, glided.lead)
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    stack.place.scroll(
      ScrollInput(
        timestamp: CACurrentMediaTime(), delta: .zero, precise: true, phase: .mayBegin))
    XCTAssertFalse(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    XCTAssertNil(stack.glideTarget)
    let stopped = stack.position.y
    lead.height = 400
    stack.redrawZone(lead)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, stopped + 300,
      accuracy: 0.001, "見えている先頭を保つずらしだけ動く")
  }

  /// 載っている面の範囲をなめらかに見せると、面の区画の中の目的地へスクロールし、上の区画の高さが変わっても同じ行へ着く。
  func testSmoothRevealOnAStackedSurfaceKeepsItsRow() throws {
    let glided = try makeStack()
    let (stack, lead, b) = (glided.stack, glided.lead, glided.b)
    let instant = try makeStack()
    instant.b.surface.reveal(
      from: RowPosition(line: 30), to: RowPosition(line: 31), policy: .center)
    instant.stack.flush()
    let expected = instant.stack.position.y
    b.surface.reveal(
      from: RowPosition(line: 30), to: RowPosition(line: 31), policy: .center,
      motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, expected, accuracy: 0.001,
      "一瞬で見せたときと同じ所へ着く")
    lead.height = 250
    stack.redrawZone(lead)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, expected + 150,
      accuracy: 0.001)
  }

  /// 一瞬の位置を置けば、動きは止まってそれに従う。
  func testInstantPositionOverridesTheGlide() throws {
    let stack = try makeStack().stack
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    stack.scroll(toSection: "gap")
    stack.flush()
    XCTAssertFalse(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    XCTAssertNil(stack.glideTarget)
    XCTAssertEqual(stack.position.y, 100, accuracy: 0.001)
  }
}
