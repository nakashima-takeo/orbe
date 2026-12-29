import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

@MainActor
final class SurfaceStackGlideTests: EngineTestCase {
  let glide = ScrollGlide(
    duration: 0.24, control1: CGPoint(x: 0.2, y: 0), control2: CGPoint(x: 0, y: 1))

  struct Glided {
    let stack: MetalSurfaceStack
    let lead: BoxZone
    let mid: BoxZone
    let b: Opened
  }

  func makeStack(longLine: Bool = false) throws -> Glided {
    let lines = (0..<40).map { row -> String in
      if longLine, row == 0 { return String(repeating: "x", count: 240) }
      return "let b\(row) = \(row)"
    }.joined(separator: "\n")
    let b = try openForStack(lines, wraps: !longLine)
    let lead = BoxZone(height: 100)
    let mid = BoxZone(height: 100)
    let stack = makeSurfaceStack()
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

  func testRevealingAVisibleRowDuringAGlideKeepsTheOriginalRowAsAnchor() throws {
    let scene = try makeStack()
    let (stack, surface) = (scene.stack, scene.b.surface)
    let zone = BoxZone(height: 36)
    surface.setRows(SurfaceRows(insertions: [RowInsertion(line: 25, content: .zone(zone))]))
    stack.flush()
    var slow = glide
    slow.duration = 30
    surface.reveal(
      from: RowPosition(line: 30), to: RowPosition(line: 31), policy: .center,
      motion: .smooth(slow))
    let destination = stack.shownPosition.y
    stack.flush()
    XCTAssertTrue(stack.isGliding)
    XCTAssertTrue(surface.viewport.lines.contains { $0.contains(0) })
    surface.reveal(
      from: RowPosition(line: 0), to: RowPosition(line: 1), policy: .minimal,
      motion: .smooth(slow))
    XCTAssertNil(stack.pendingPosition)
    zone.height += 90
    surface.redrawZone(zone)
    stack.flush()
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 60).position.y, destination + 90,
      accuracy: 0.001)
  }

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
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position.y, 0, accuracy: 0.001,
      "lead の上端 0 に着く")
  }

  func testRetargetingAGlideKeepsAHorizontalReveal() throws {
    let glided = try makeStack(longLine: true)
    let (stack, mid) = (glided.stack, glided.mid)
    stack.scroll(toSection: "b", motion: .smooth(glide))
    stack.flush()
    XCTAssertTrue(stack.place.scroll.reveal(900...920, lineWidth: 2000, area: 800))
    XCTAssertEqual(
      stack.place.scroll.peek(at: CACurrentMediaTime()).position.x, 120, accuracy: 0.001,
      "前提: 横寄せで横位置が 120 になる")
    mid.height = 400
    stack.redrawZone(mid)
    stack.flush()
    let end = stack.place.scroll.peek(at: CACurrentMediaTime() + 1).position
    XCTAssertEqual(end.y, 2500, accuracy: 0.001)
    XCTAssertEqual(end.x, 120, accuracy: 0.001, "途中の横寄せを保つ")
  }
}
