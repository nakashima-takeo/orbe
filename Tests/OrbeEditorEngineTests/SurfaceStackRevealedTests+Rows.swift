import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceStackRevealedTests {
  func singleSurface(_ insertions: [RowInsertion], height: CGFloat = 364) throws -> Opened {
    let opened = try open(rows(90), size: CGSize(width: 800, height: height))
    opened.surface.setPresentation(
      SurfacePresentation(showsMinimap: false), rows: SurfaceRows(insertions: insertions))
    opened.stack.flush()
    return opened
  }

  func testSuccessiveResizesKeepTheRevealedRowAndTheFirstVisibleRowIndependent() throws {
    let above = BoxZone(height: 18)
    let first = BoxZone(height: 18)
    let second = BoxZone(height: 18)
    let opened = try singleSurface([
      RowInsertion(line: 10, content: .zone(above)),
      RowInsertion(line: 44, content: .zone(first)),
      RowInsertion(line: 47, content: .zone(second)),
    ])
    let (stack, surface) = (opened.stack, opened.surface)
    surface.reveal(from: RowPosition(line: 50), to: RowPosition(line: 51), policy: .center)
    stack.flush()
    let top = surface.viewport.top
    let position = stack.position.y
    XCTAssertLessThan(top.line, 44)
    second.height += 180
    surface.redrawZone(second)
    first.height += 54
    surface.redrawZone(first)
    above.height += 36
    surface.redrawZone(above)
    XCTAssertEqual(stack.shownPosition.y, position + 270, accuracy: 0.001)
    XCTAssertEqual(surface.pending.shift, 36, accuracy: 0.001)
    stack.userDidInput()
    XCTAssertEqual(stack.pendingRevealedShift, 0)
    stack.flush()
    XCTAssertEqual(stack.position.y, position + 36, accuracy: 0.001)
    XCTAssertEqual(surface.viewport.top, top)
  }

  func testShrinkingAnEarlierZoneKeepsTheGlideInBoundsAndCentersTheRow() throws {
    let earlier = BoxZone(height: 180)
    let opened = try singleSurface([RowInsertion(line: 5, content: .zone(earlier))], height: 604)
    let (stack, surface) = (opened.stack, opened.surface)
    let glide = ScrollGlide(duration: 30, control1: .zero, control2: CGPoint(x: 1, y: 1))
    surface.reveal(
      from: RowPosition(line: 25), to: RowPosition(line: 26), policy: .center,
      motion: .smooth(glide))
    stack.flush()
    let start = CACurrentMediaTime()
    earlier.height = 36
    surface.redrawZone(earlier)
    stack.flush()

    let quarter = start + glide.duration * 0.25
    XCTAssertTrue(stack.isGliding(at: quarter))
    XCTAssertEqual(stack.place.scroll.peek(at: quarter).position.y, 0, accuracy: 0.001)
    let landing = stack.place.scroll.peek(at: start + glide.duration).position.y
    XCTAssertEqual(
      surface.rows.y(ofLine: 25) + surface.rows.lineHeight / 2 - landing, 300, accuracy: 0.001)
  }

  func testARevealedZoneKeepsItsTopWhenVisibleOrGrowing() throws {
    let zone = BoxZone(height: 620)
    let opened = try singleSurface([RowInsertion(line: 30, content: .zone(zone))])
    let (stack, surface) = (opened.stack, opened.surface)
    surface.reveal(zone, from: 0, to: 60, policy: .center)
    stack.flush()
    let position = stack.position.y
    XCTAssertLessThan(position, surface.rows.top(ofBlock: 0))
    for height in [800, 480] {
      zone.height = CGFloat(height)
      surface.redrawZone(zone)
      stack.flush()
      XCTAssertEqual(stack.position.y, position, accuracy: 0.001)
    }
    surface.reveal(
      from: RowPosition(line: 30, offset: -12), to: RowPosition(line: 30, offset: -11),
      policy: .center)
    stack.flush()
    let inside = stack.position.y
    XCTAssertGreaterThan(inside, surface.rows.top(ofBlock: 0))
    zone.height += 90
    surface.redrawZone(zone)
    stack.flush()
    XCTAssertEqual(stack.position.y, inside, accuracy: 0.001)
  }

  func testShrinkingATallLastCommentKeepsItsStartUntilTheBottomEntersTheViewport() throws {
    let zone = BoxZone(height: 2800)
    let opened = try singleSurface([RowInsertion(line: 0, content: .zone(zone))], height: 504)
    let (stack, surface) = (opened.stack, opened.surface)
    surface.reveal(zone, from: 1200, to: 2800, policy: .minimal)
    stack.flush()
    XCTAssertEqual(stack.position.y, 1200, accuracy: 0.001)

    zone.height = 2100
    surface.redrawZone(zone)
    XCTAssertEqual(stack.pendingRevealedShift, 0, accuracy: 0.001)
    stack.flush()
    XCTAssertEqual(stack.position.y, 1200, accuracy: 0.001)

    zone.height = 1500
    surface.redrawZone(zone)
    stack.flush()
    XCTAssertEqual(stack.position.y, 1000, accuracy: 0.001)
  }

  func testShrinkingARevealedZoneKeepsItsBottomUntilItsTopIsVisible() throws {
    for (motion, flush) in [
      (ScrollMotion.instant, false), (.smooth(Self.glide(30)), true), (.instant, true),
    ] {
      let zone = BoxZone(height: 1200)
      let opened = try singleSurface([RowInsertion(line: 30, content: .zone(zone))])
      let (stack, surface) = (opened.stack, opened.surface)
      let top = surface.rows.top(ofBlock: 0)
      surface.reveal(zone, from: 1140, to: 1200, policy: .minimal, motion: motion)
      let bottom = top + surface.rows.heights[0] - stack.shownPosition.y
      XCTAssertGreaterThan(stack.shownPosition.y, top)
      XCTAssertEqual(bottom, 360, accuracy: 0.001)
      if flush { stack.flush() }

      zone.height = 600
      surface.redrawZone(zone)
      stack.flush()
      let landing = CACurrentMediaTime() + 60
      let position = stack.place.scroll.peek(at: landing).position.y
      XCTAssertEqual(top + surface.rows.heights[0] - position, bottom, accuracy: 0.001)

      zone.height = 480
      surface.redrawZone(zone)
      zone.height = 120
      surface.redrawZone(zone)
      stack.flush()
      XCTAssertEqual(stack.place.scroll.peek(at: landing).position.y, top, accuracy: 0.001)
    }
  }

  func testTheRevealedShiftInvalidatesTheCachedPositionAndPrecedesWheelInput() throws {
    let opened = try singleSurface([])
    let (stack, surface) = (opened.stack, opened.surface)
    surface.reveal(from: RowPosition(line: 40), to: RowPosition(line: 41), policy: .center)
    stack.flush()
    let cache = StackShownCache()
    let before = cache.shown(of: stack)
    stack.shiftRevealed(from: surface) { _, _, _ in 54 }
    XCTAssertEqual(cache.shown(of: stack).position.y, before.position.y + 54, accuracy: 0.001)
    stack.place.scroll(
      ScrollInput(timestamp: CACurrentMediaTime(), delta: SIMD2(0, -1), precise: false))
    XCTAssertEqual(
      stack.position.y, before.position.y + 54 + ScrollPhysics.wheelStep, accuracy: 0.001)
    XCTAssertNil(stack.revealed)
    XCTAssertEqual(stack.pendingRevealedShift, 0)
  }

  func testTheRevealedSegmentFollowsItsFirstCharacterAcrossSuccessiveWraps() throws {
    let long = String(repeating: "word ", count: 250)
    let size = CGSize(width: 480, height: 364)
    let opened = try open(rows(30) + long + "\n" + rows(30), size: size)
    let (stack, surface) = (opened.stack, opened.surface)
    var segment = 8
    XCTAssertGreaterThan(surface.rows.segments(ofLine: 30), segment)
    surface.reveal(
      from: RowPosition(line: 30, offset: segment), to: RowPosition(line: 30, offset: segment + 1),
      policy: .center)
    stack.flush()
    let top = surface.rows.y(ofSegment: segment, line: 30) - stack.position.y
    for width in [CGFloat(300), 800] {
      let column = surface.rows.columns(ofSegment: segment, line: 30).head
      surface.placeStateDidChange(size: CGSize(width: width, height: size.height))
      stack.flush()
      let next = surface.rows.segment(ofColumn: column, line: 30)
      XCTAssertNotEqual(next, segment)
      segment = next
      XCTAssertEqual(
        surface.rows.y(ofSegment: segment, line: 30) - stack.position.y, top, accuracy: 0.001)
    }
  }

  func testRemovingAZoneKeepsTheInsertedRowAboveItAcrossFractionalResizes() throws {
    let earlier = BoxZone(height: 37.5)
    let target = BoxZone(height: 40.5)
    var insertions = [
      RowInsertion(line: 35, content: .lines([InsertedLine(), InsertedLine()])),
      RowInsertion(line: 35, content: .zone(earlier)),
      RowInsertion(line: 35, content: .lines([InsertedLine(), InsertedLine()])),
      RowInsertion(line: 35, content: .zone(target)),
      RowInsertion(line: 35, content: .lines([InsertedLine()])),
    ]
    let opened = try singleSurface(insertions)
    let (stack, surface) = (opened.stack, opened.surface)
    surface.reveal(target, from: 0, to: 40, policy: .center)
    stack.flush()
    let position = stack.position.y
    insertions.remove(at: 3)
    transactMetalTextSurfaces {
      surface.setRows(SurfaceRows(insertions: insertions))
      earlier.height += 53.5
      surface.redrawZone(earlier)
    }
    stack.flush()
    let row = LineRow(line: 35, offset: -2)
    let anchor = SurfaceAnchor(surfaceID: surface.id, target: .row(row))
    XCTAssertEqual(stack.revealed?.anchor, .surface(anchor))
    XCTAssertEqual(stack.position.y, position + 53.5, accuracy: 0.001)
    earlier.height -= 61
    surface.redrawZone(earlier)
    stack.flush()
    XCTAssertEqual(stack.position.y, position - 7.5, accuracy: 0.001)
  }

  func testRemovingAZoneUsesThePrecedingDocumentLineOrSectionTop() throws {
    for boundary in [0, 30] {
      let zone = BoxZone(height: 45)
      let opened = try singleSurface([RowInsertion(line: boundary, content: .zone(zone))])
      let (stack, surface) = (opened.stack, opened.surface)
      surface.reveal(zone, from: 0, to: 45, policy: .center)
      stack.flush()
      surface.setRows(SurfaceRows())
      stack.flush()
      let row = SurfaceAnchor(surfaceID: surface.id, target: .row(LineRow(line: 29)))
      XCTAssertEqual(stack.revealed?.anchor, boundary == 0 ? .top : .surface(row))
    }
  }
}
