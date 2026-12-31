import Foundation
import OrbeRemoteWire
import XCTest

@testable import Orbe

final class RequestEndingsTests: OrbeTestCase {
  private func accepted(
    _ id: String, _ optionId: String = "cli:allow", by device: UInt8 = 1
  ) -> RequestEndings.AcceptedAnswer {
    RequestEndings.AcceptedAnswer(
      deviceKey: Data([device]), answer: RemoteRequestAnswer(requestId: id, optionId: optionId))
  }

  func testTheSameAnswerFromTheSameDeviceIsAccepted() {
    var endings = RequestEndings()
    XCTAssertNil(endings.outcome(of: accepted("a")))
    endings.record(["a", "b"], .answered)
    XCTAssertEqual(endings.outcome(of: accepted("a")), .alreadyAnswered)

    endings.accept(accepted("a"))

    XCTAssertEqual(endings.outcome(of: accepted("a")), .accepted)
    XCTAssertEqual(endings.outcome(of: accepted("a", "cli:reject")), .alreadyAnswered)
    XCTAssertEqual(endings.outcome(of: accepted("a", by: 2)), .alreadyAnswered)
    XCTAssertEqual(endings.outcome(of: accepted("b")), .alreadyAnswered)
  }

  func testTheFirstEndingIsKept() {
    var endings = RequestEndings()
    endings.record(["a"], .agentEnded)
    endings.record(["a", "b"], .closed)
    XCTAssertEqual(endings.outcome(of: accepted("a")), .notDelivered(.agentEnded))
    XCTAssertEqual(endings.outcome(of: accepted("b")), .notDelivered(.closed))
  }

  func testTheOldestIsForgottenWhenFull() {
    var endings = RequestEndings()
    endings.record(["first", "second"], .closed)
    endings.accept(accepted("second"))
    endings.record((0..<RequestEndings.capacity - 1).map(String.init), .closed)
    XCTAssertNil(endings.outcome(of: accepted("first")))
    XCTAssertEqual(endings.outcome(of: accepted("second")), .accepted)
  }
}
