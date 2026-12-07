import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

/// 面の並びを、なめらかにスクロールする。並びは、高さ 100 の先頭の絵・高さ 2000 の空き・高さ 100 の途中の絵（見えている
/// 先頭の区画より下で、目的地より上）・40 行の面（上端 2200）で、見えている高さは 600。壊れると、スレッドへ移る途中で
/// 上の区画の高さが変わったときに着く位置がずれたり、指で触れても動きが止まらなかったりする。
@MainActor
final class SurfaceStackGlideTests: EngineTestCase {
  private let glide = ScrollGlide(
    duration: 0.24, control1: CGPoint(x: 0.2, y: 0), control2: CGPoint(x: 0, y: 1))

  private struct Glided {
    let stack: MetalSurfaceStack
    let lead: BoxZone
    let mid: BoxZone
    let b: Opened
  }

  private func makeStack(longLine: Bool = false) throws -> Glided {
    let lines = (0..<40).map { row -> String in
      if longLine, row == 0 { return String(repeating: "x", count: 240) }
      return "let b\(row) = \(row)"
    }.joined(separator: "\n")
    let b = try openForStack(lines)
    let lead = BoxZone(height: 100)
    let mid = BoxZone(height: 100)
    let stack = MetalSurfaceStack(style: Self.style(), overview: .thumbs)
    stack.view.appearance = NSAppearance(named: .darkAqua)
    stack.viewStateDidChange(
      size: CGSize(width: 800, height: 600), scale: 2, space: FrameMaterial.defaultSpace,
      visible: false)
    stack.setSections(
      [
        StackSection(id: "lead", body: .picture(lead)),
        StackSection(id: "gap", body: .space(estimatedHeight: 2000)),
        StackSection(id: "mid", body: .picture(mid)),
        StackSection(id: "b", body: .surface(b.surface)),
      ], layout: StackLayout())
    stack.flush()
    return Glided(stack: stack, lead: lead, mid: mid, b: b)
  }

  /// 区画の頭へなめらかにスクロールすると、遠ければ手前 1 画面まで寄せてからスクロールし、時間が経てば区画の頭に着く。
  func testSmoothScrollToSectionGlidesToItsTop() throws {
    let stack = try makeStack().stack
    let before = CACurrentMediaTime()
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    let now = CACurrentMediaTime()
    XCTAssertTrue(stack.place.scroll.isGliding(at: now))
    XCTAssertEqual(
      stack.place.scroll.peek(at: before).position.y, 2200 - 600, accuracy: 0.001,
      "始まりの位置は目的地の手前 1 画面")
    XCTAssertEqual(stack.place.scroll.peek(at: now + 1).position.y, 2200, accuracy: 0.001)
  }

  /// スクロールしている途中に、見えている先頭の区画より下・目的地より上の区画の高さが変わっても、目的地は同じ区画の頭へ追従する。
  func testGlideFollowsTheTargetSectionWhenSectionsAboveResize() throws {
    let glided = try makeStack()
    let (stack, mid) = (glided.stack, glided.mid)
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    // 手前 1 画面（y=1600）の見えている先頭は gap なので、その下の mid が伸びても anchorShift は 0。
    // 目的地の出し直し（retargetGlide）だけが b の新しい上端 2500 へ追従させられる。
    mid.height = 400
    stack.redrawZone(mid)
    stack.flush()
    let now = CACurrentMediaTime()
    XCTAssertTrue(stack.place.scroll.isGliding(at: now), "動きは続く")
    XCTAssertEqual(stack.place.scroll.peek(at: now + 1).position.y, 2500, accuracy: 0.001)
  }

  /// 利用者のスクロールで動きは止まり、その後に目的地より上の区画が伸びても目的地へ動き直さない。
  func testUserScrollStopsTheGlide() throws {
    let glided = try makeStack()
    let (stack, lead, mid) = (glided.stack, glided.lead, glided.mid)
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    stack.place.scroll(
      ScrollInput(
        timestamp: CACurrentMediaTime(), delta: .zero, precise: true, phase: .mayBegin))
    XCTAssertFalse(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    let stopped = stack.position.y
    mid.height = 400
    stack.redrawZone(mid)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, stopped, accuracy: 0.001,
      "止めた後に下の区画が伸びても目的地へ再発進しない")
    lead.height = 400
    stack.redrawZone(lead)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, stopped + 300,
      accuracy: 0.001, "見えている先頭を保つずらしだけ動く")
  }

  /// 載っている面の範囲をなめらかに見せると、面の区画の中の目的地へスクロールし、途中の区画の高さが変わっても同じ行へ着く。
  func testSmoothRevealOnAStackedSurfaceKeepsItsRow() throws {
    let glided = try makeStack()
    let (stack, mid, b) = (glided.stack, glided.mid, glided.b)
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
    mid.height = 250
    stack.redrawZone(mid)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, expected + 150,
      accuracy: 0.001)
  }

  /// 載っている面の絵の差し込みの中の範囲をなめらかに見せても、一瞬で見せたときと同じ位置に着き、上の区画の変化へ追従する。
  func testSmoothRevealOfAnInlineZoneOnAStackedSurfaceKeepsItsSpan() throws {
    let instant = try makeStack()
    let instantZone = BoxZone(height: 180)
    instant.b.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 20, content: .zone(instantZone))]))
    instant.b.surface.reveal(instantZone, from: 120, to: 170, policy: .minimal)
    instant.stack.flush()
    let expected = instant.stack.position.y

    let glided = try makeStack()
    let zone = BoxZone(height: 180)
    glided.b.surface.setPresentation(
      SurfacePresentation(showsMinimap: false),
      rows: SurfaceRows(insertions: [RowInsertion(line: 20, content: .zone(zone))]))
    glided.b.surface.reveal(zone, from: 120, to: 170, policy: .minimal, motion: .smooth(glide))
    glided.stack.flush()
    XCTAssertTrue(glided.stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    XCTAssertEqual(
      glided.stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, expected,
      accuracy: 0.001)
    glided.mid.height = 260
    glided.stack.redrawZone(glided.mid)
    glided.stack.flush()
    XCTAssertEqual(
      glided.stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, expected + 160,
      accuracy: 0.001)
  }

  /// 一瞬の位置を置けば、動きは止まってそれに従い、後続の高さ変化でも元の目的地へ戻らない。
  func testInstantPositionOverridesTheGlide() throws {
    let glided = try makeStack()
    let (stack, mid) = (glided.stack, glided.mid)
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    stack.scroll(toSection: "gap")
    stack.flush()
    XCTAssertFalse(stack.place.scroll.isGliding(at: CACurrentMediaTime()))
    XCTAssertEqual(stack.position.y, 100, accuracy: 0.001)
    mid.height = 400
    stack.redrawZone(mid)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, 100, accuracy: 0.001)
  }

  /// 上向きのなめらかな送りの途中で目的地自身の高さが変わっても、目的地の上端に着く（anchorShift で押し下げられない）。
  func testUpwardGlideKeepsTheTargetWhenTheTargetSectionGrows() throws {
    let glided = try makeStack()
    let (stack, lead) = (glided.stack, glided.lead)
    stack.scroll(toSection: "b")
    stack.flush()
    stack.scroll(toSection: "lead", motion: .smooth(glide))
    stack.flush()
    lead.height = 400
    stack.redrawZone(lead)
    stack.flush()
    XCTExpectFailure("既知の不具合: 上向き glide 中に目的地自身が伸びると top 不変で retargetGlide が走らず shift 分ずれる") {
      XCTAssertEqual(
        stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, 0, accuracy: 0.001,
        "lead の上端 0 に着く")
    }
  }

  /// なめらかな送りを置いた直後、最初の flush の前に上の区画の高さが変わっても、新しい上端へ送る。
  func testResizeBeforeTheFirstFlushOfAGlideUpdatesTheTarget() throws {
    let glided = try makeStack()
    let (stack, mid) = (glided.stack, glided.mid)
    stack.scroll(toSection: "b", motion: .smooth(glide))
    mid.height = 400
    stack.redrawZone(mid)
    stack.flush()
    XCTExpectFailure("既知の不具合: pendingPosition の flush 前リサイズで古い座標へ発進し glideTarget.top が新値で上書きされる") {
      XCTAssertEqual(
        stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, 2500, accuracy: 0.001,
        "flush 前の高さ変化を反映した b の上端 2500 に着く")
    }
  }

  /// なめらかな送りの途中で横の寄せが入った後に上の区画の高さが変わっても、横の位置が元へ戻らない。
  func testRetargetingAGlideKeepsAHorizontalReveal() throws {
    let glided = try makeStack(longLine: true)
    let (stack, mid) = (glided.stack, glided.mid)
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.place.scroll.reveal(120...140, lineWidth: 2000, area: 800))
    mid.height = 400
    stack.redrawZone(mid)
    stack.flush()
    let end = stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position
    XCTAssertEqual(end.y, 2500, accuracy: 0.001)
    XCTExpectFailure("既知の不具合: retargetGlide が保存時の target.x(0) で placePosition し、途中の placeX を上書きする")
    {
      XCTAssertEqual(end.x, 120, accuracy: 0.001, "途中の横寄せを保つ")
    }
  }
}
