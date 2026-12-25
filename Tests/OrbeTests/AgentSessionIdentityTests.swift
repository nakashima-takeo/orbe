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

  func testUnsafeSessionIdNormalizesToNilAndDoesNotOverwriteExistingValidIdentity() {
    for bad in ["", "-", "-r", "--dangerously-skip-permissions", "a b", "a;b"] {
      XCTAssertNil(AgentSession(command: "claude", sessionId: bad).sessionId, bad)
    }

    let session = AgentSession(command: "claude", sessionId: "valid-1")
    XCTAssertEqual(
      session.updated(command: "claude", sessionId: "--dangerously-skip-permissions"),
      session, "同一 CLI の不正新値は無視して既存の正当な sessionId を維持する")
    XCTAssertEqual(
      session.updated(command: "claude", sessionId: ""),
      session, "空文字でも既存の正当な sessionId を消さない")
    XCTAssertEqual(
      session.updated(command: "codex", sessionId: "--dangerously-skip-permissions"),
      AgentSession(command: "codex", sessionId: nil), "別 CLI への切替時は不正新値も旧 ID も残さない")
  }
}
