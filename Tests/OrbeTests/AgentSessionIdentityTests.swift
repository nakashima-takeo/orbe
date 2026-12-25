import XCTest

@testable import Orbe

final class AgentSessionIdentityTests: OrbeTestCase {

  func testSessionIdStickyWithinSameCommand() {
    let session = AgentSession(command: "claude", sessionId: "a")
    XCTAssertEqual(
      session.updated(command: "claude", sessionId: nil),
      AgentSession(command: "claude", sessionId: "a"), "新値なしなら維持")
    XCTAssertEqual(
      session.updated(command: "claude", sessionId: "b"),
      AgentSession(command: "claude", sessionId: "b"), "新値があれば更新")
  }

  func testSessionIdDroppedWhenCommandChanges() {
    let session = AgentSession(command: "claude", sessionId: "a")
    XCTAssertEqual(
      session.updated(command: "codex", sessionId: nil),
      AgentSession(command: "codex", sessionId: nil), "他 CLI の id は resume 不能なので捨てる")
    XCTAssertEqual(
      session.updated(command: "codex", sessionId: "c1"),
      AgentSession(command: "codex", sessionId: "c1"), "新 CLI 自身の id は載る")
  }
}
