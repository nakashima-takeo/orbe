import XCTest

@testable import Orbe

final class SurfaceVisibilityTests: OrbeTestCase {
  func testFirstSendAlwaysFires() {
    var visibleFirst = SurfaceOcclusionGate()
    XCTAssertTrue(visibleFirst.shouldSend(true))

    var hiddenFirst = SurfaceOcclusionGate()
    XCTAssertTrue(hiddenFirst.shouldSend(false))
  }

  func testSendsOnlyWhenTheValueTurns() {
    var gate = SurfaceOcclusionGate()
    XCTAssertTrue(gate.shouldSend(true))
    XCTAssertFalse(gate.shouldSend(true))
    XCTAssertTrue(gate.shouldSend(false))
    XCTAssertFalse(gate.shouldSend(false))
    XCTAssertTrue(gate.shouldSend(true))
  }
}
