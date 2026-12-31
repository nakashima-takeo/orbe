import Foundation
import XCTest

@testable import OrbeSessionLog

final class SessionEventCodingTests: XCTestCase {
  private func json(_ event: SessionEvent) throws -> [String: Any] {
    let data = try SessionLogWriter.encodeLine(event)
    return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  func testOpenedCarriesNoOriginReasonOrTitle() throws {
    let obj = try json(Fixture.opened("a", at: 0))
    XCTAssertEqual(obj["event"] as? String, "opened")
    XCTAssertNil(obj["origin"])
    XCTAssertNil(obj["reason"])
    XCTAssertNil(obj["title"])
    XCTAssertEqual((obj["agent"] as? [String: Any])?["sessionId"] as? String, "a")
    XCTAssertEqual((obj["workspace"] as? [String: Any])?["rootPath"] as? String, "/repo")
  }

  func testClosedCarriesOriginAndOptionalReason() throws {
    let with = try json(Fixture.closed("a", at: 0, origin: .agent, reason: "logout"))
    XCTAssertEqual(with["event"] as? String, "closed")
    XCTAssertEqual(with["origin"] as? String, "agent")
    XCTAssertEqual(with["reason"] as? String, "logout")
    let without = try json(Fixture.closed("a", at: 0, origin: .controlAPI))
    XCTAssertEqual(without["origin"] as? String, "controlAPI")
    XCTAssertNil(without["reason"])
  }

  func testClosedCarriesTitleOnlyWhenNonEmpty() throws {
    let with = try json(Fixture.closed("a", at: 0, title: "swift test"))
    XCTAssertEqual(with["title"] as? String, "swift test")
    XCTAssertNil(try json(Fixture.closed("a", at: 0))["title"])
    XCTAssertNil(try json(Fixture.closed("a", at: 0, title: ""))["title"], "空のタイトルは省略")
    XCTAssertNil(Fixture.closed("a", at: 0, title: "").closeTitle, "構築時に nil へ正規化")
  }

  func testTimestampIsUTCWithMillisecondsAndZ() throws {
    let obj = try json(Fixture.opened("a", at: 0.5))
    XCTAssertEqual(obj["ts"] as? String, "2027-01-15T08:00:00.500Z")
  }

  func testRoundTripPreservesEvent() throws {
    for event in [
      Fixture.opened("a", at: 1.25),
      Fixture.closed("b", at: 2, origin: .unresolved),
      Fixture.closed("c", at: 3, origin: .gesture, reason: "x"),
      Fixture.closed("d", at: 4, origin: .process, title: "deploy-api"),
    ] {
      let line = try SessionLogWriter.encodeLine(event)
      XCTAssertEqual(try JSONDecoder().decode(SessionEvent.self, from: line), event)
    }
  }

  func testWholeSecondTimestampIsAccepted() throws {
    let line = """
      {"ts":"2027-01-15T08:00:00Z","event":"opened","workspace":{"name":"w","rootPath":"/r"},\
      "cwd":"/r","agent":{"command":"claude","sessionId":"a"}}
      """
    let event = try JSONDecoder().decode(SessionEvent.self, from: Data(line.utf8))
    XCTAssertEqual(event.ts, Fixture.base)
  }

  func testOpenedWithOriginReasonOrTitleIsUndecodable() {
    for extra in [#""origin":"process","#, #""reason":"x","#, #""title":"x","#] {
      let line = """
        {"ts":"2027-01-15T08:00:00Z","event":"opened",\(extra)\
        "workspace":{"name":"w","rootPath":"/r"},"cwd":"/r",\
        "agent":{"command":"claude","sessionId":"a"}}
        """
      XCTAssertThrowsError(
        try JSONDecoder().decode(SessionEvent.self, from: Data(line.utf8)), extra)
    }
  }

  func testEmptyTitleOnTheWireDecodesAsNil() throws {
    let line = """
      {"ts":"2027-01-15T08:00:00Z","event":"closed","origin":"gesture","title":"",\
      "workspace":{"name":"w","rootPath":"/r"},"cwd":"/r",\
      "agent":{"command":"claude","sessionId":"a"}}
      """
    XCTAssertNil(try JSONDecoder().decode(SessionEvent.self, from: Data(line.utf8)).closeTitle)
  }

  func testTimestampIsHeldAtWirePrecision() throws {
    let event = Fixture.opened("a", at: 0.1234567)
    let line = try SessionLogWriter.encodeLine(event)
    XCTAssertEqual(
      try JSONDecoder().decode(SessionEvent.self, from: line), event,
      "メモリの値と読み戻した値が等しい（ミリ秒未満は構築時に落ちる）")
  }

  func testUnparsableTimestampIsUndecodable() {
    let line = """
      {"ts":"yesterday","event":"opened","workspace":{"name":"w","rootPath":"/r"},\
      "cwd":"/r","agent":{"command":"claude","sessionId":"a"}}
      """
    XCTAssertThrowsError(try JSONDecoder().decode(SessionEvent.self, from: Data(line.utf8)))
  }

  func testAgentSessionIdAcceptsSafeIdentifiersAndRejectsLeadingDashOrUnsafeCharacters() {
    for valid in [
      "27d05777-57b4-4baa-9532-bc4cac1375cb",
      "s-1",
      "_sess-1",
      ".sess_2",
      "my_session.1",
      "セッション1",
      "セッションカ\u{3099}1",
      "cafe\u{0301}",
      String(repeating: "a", count: 255),
    ] {
      XCTAssertTrue(AgentSessionId.isSafe(valid), valid)
    }

    for invalid in [
      "",
      "-",
      "-r",
      "--",
      "--resume",
      "--dangerously-skip-permissions",
      "-\u{0301}",
      "-\u{0301}abc",
      "a b",
      "a;rm",
      "a/b",
      "a\nb",
      "a\0b",
      "\u{0D4E};",
      "\u{0D4E}'\u{0301}\u{0D4E};.\u{0D4E}/pwn\u{0D4E}'\u{0301}",
      "\u{0D4E}'\u{0301}\u{0D4E} -p\u{0D4E}'\u{0301}",
      "a\u{200D}b",
      ".",
      "..",
      String(repeating: "a", count: 256),
    ] {
      XCTAssertFalse(AgentSessionId.isSafe(invalid), invalid)
    }
  }

  func testAgentInitValidatesSessionId() {
    let valid = SessionEvent.Agent(command: "claude", sessionId: "s-1")
    XCTAssertEqual(valid?.command, "claude")
    XCTAssertEqual(valid?.sessionId, "s-1")

    for bad in ["", "-", "-r", "--dangerously-skip-permissions", "-\u{0301}a", "a;b", "a b"] {
      XCTAssertNil(SessionEvent.Agent(command: "claude", sessionId: bad), bad)
    }
  }

  func testUnsafeSessionIdIsUndecodable() throws {
    for bad in ["", "-", "-r", "--dangerously-skip-permissions", "-\u{0301}a", "a;b", "a b"] {
      let agentPayload: [String: Any] = ["command": "claude", "sessionId": bad]
      let agentData = try JSONSerialization.data(withJSONObject: agentPayload)
      XCTAssertThrowsError(
        try JSONDecoder().decode(SessionEvent.Agent.self, from: agentData), bad)

      let eventPayload: [String: Any] = [
        "ts": "2027-01-15T08:00:00Z",
        "event": "opened",
        "workspace": ["name": "w", "rootPath": "/r"],
        "cwd": "/r",
        "agent": agentPayload,
      ]
      let eventData = try JSONSerialization.data(withJSONObject: eventPayload)
      XCTAssertThrowsError(try JSONDecoder().decode(SessionEvent.self, from: eventData), bad)
    }
  }
}
