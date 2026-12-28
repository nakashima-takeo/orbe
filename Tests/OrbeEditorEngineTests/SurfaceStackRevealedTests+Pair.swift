import AppKit
import OrbeEditorCore
import XCTest

@testable import OrbeEditorEngine

extension SurfaceStackRevealedTests {
  private func pairedStack() throws -> Stacked {
    let left = try openForStack(rows(90))
    let right = try openForStack(rows(90))
    let stack = stackPair(left.surface, right.surface, size: CGSize(width: 400, height: 360))
    return Stacked(stack: stack, a: left, b: right)
  }

  func testTheLeftZoneAndItsGapFollowTheSameResizeOnce() throws {
    let pair = try pairedStack()
    let (stack, left, right) = (pair.stack, pair.a.surface, pair.b.surface)
    let earlier = BoxZone(height: 36)
    let target = BoxZone(height: 36)
    transactMetalTextSurfaces {
      left.setRows(
        SurfaceRows(insertions: [
          RowInsertion(line: 40, content: .gap(earlier)),
          RowInsertion(line: 40, content: .zone(target)),
        ]))
      right.setRows(
        SurfaceRows(insertions: [
          RowInsertion(line: 40, content: .zone(earlier)),
          RowInsertion(line: 40, content: .gap(target)),
        ]))
    }
    stack.flush()
    left.reveal(target, from: 0, to: 36, policy: .center)
    stack.flush()
    let position = stack.position.y
    let anchor = SurfaceAnchor(surfaceID: right.id, target: .zone(ObjectIdentifier(target)))
    XCTAssertEqual(stack.revealed?.anchor, .surface(anchor))

    let gap = RowPosition(line: 40, offset: -1)
    right.reveal(from: gap, to: RowPosition(line: 40), policy: .minimal)
    earlier.height += 54
    right.redrawZone(earlier)
    XCTAssertEqual(stack.pendingRevealedShift, 54, accuracy: 0.001)
    XCTAssertEqual(stack.shownPosition.y, position + 54, accuracy: 0.001)
    stack.flush()
    XCTAssertEqual(stack.revealed?.anchor, .surface(anchor))
    XCTAssertEqual(stack.pendingRevealedShift, 0)
    XCTAssertEqual(stack.position.y, position + 54, accuracy: 0.001)
    target.height += 80
    left.redrawZone(target)
    stack.flush()
    XCTAssertEqual(stack.position.y, position + 54, accuracy: 0.001)
  }

  func testALeftZoneWithoutAGapUsesItsOwnSurface() throws {
    let pair = try pairedStack()
    let (stack, left) = (pair.stack, pair.a.surface)
    let earlier = BoxZone(height: 18)
    let target = BoxZone(height: 45)
    left.setRows(
      SurfaceRows(insertions: [
        RowInsertion(line: 38, content: .zone(earlier)),
        RowInsertion(line: 40, content: .zone(target)),
      ]))
    stack.flush()
    left.reveal(target, from: 0, to: 45, policy: .center)
    stack.flush()
    let position = stack.position.y
    earlier.height += 72
    left.redrawZone(earlier)
    stack.flush()
    XCTAssertEqual(stack.position.y, position + 72, accuracy: 0.001)
  }

  func testALeftRowShiftDoesNotChangeTheRightFirstVisibleLineBeforeUserInput() throws {
    let pair = try pairedStack()
    let (stack, left, right) = (pair.stack, pair.a.surface, pair.b.surface)
    let zone = BoxZone(height: 18)
    left.setRows(SurfaceRows(insertions: [RowInsertion(line: 46, content: .zone(zone))]))
    right.setRows(SurfaceRows(insertions: [RowInsertion(line: 46, content: .gap(zone))]))
    stack.flush()
    left.reveal(from: RowPosition(line: 50), to: RowPosition(line: 51), policy: .center)
    stack.flush()
    let position = stack.position.y
    let top = right.viewport.top
    XCTAssertLessThan(top.line, 46)
    zone.height += 180
    left.redrawZone(zone)
    XCTAssertEqual(stack.shownPosition.y, position + 180, accuracy: 0.001)
    XCTAssertEqual(right.pending.shift, 0)
    stack.userDidInput()
    stack.flush()
    XCTAssertEqual(stack.position.y, position, accuracy: 0.001)
    XCTAssertEqual(right.viewport.top, top)
  }

  func testRemovingTheLeftRowSurfaceRestoresTheRightFirstVisibleLine() throws {
    let pair = try pairedStack()
    let (stack, left, right) = (pair.stack, pair.a.surface, pair.b.surface)
    left.reveal(from: RowPosition(line: 50), to: RowPosition(line: 51), policy: .center)
    stack.flush()
    let top = right.viewport.top
    let position = stack.position.y
    stack.updateSections(
      [StackSection(id: "pair", body: .surface(right))], layout: StackLayout())
    stack.flush()
    XCTAssertEqual(stack.revealed?.anchor, .top)
    right.setRows(
      SurfaceRows(insertions: [
        RowInsertion(line: 5, content: .zone(BoxZone(height: 72))),
        RowInsertion(line: 48, content: .zone(BoxZone(height: 54))),
      ]))
    stack.flush()
    XCTAssertEqual(right.viewport.top, top)
    XCTAssertEqual(stack.position.y, position + 72, accuracy: 0.001)
  }
}
