import OrbeTestSupport
import XCTest

@testable import Orbe

final class KeptTabTests: OrbeTestCase {
  func testOnlyThePartsThatBreakTheRulesOfAReportAreDropped() {
    let receivedAt = Date(timeIntervalSinceReferenceDate: 1000)
    func kept(
      command: String = "claude", sessionId: String = "s-1", state: String = "working",
      text: String = "text", changedAt: String = "60"
    ) -> KeptTab {
      let json = """
        {"tab":7,"agent":{"command":"\(command)","sessionId":"\(sessionId)"},"report":\
        {"state":"\(state)","message":{"text":"\(text)"},"stateChangedAt":\(changedAt)}}
        """
      return KeptTab(Data(json.utf8), receivedAt: receivedAt)
    }

    XCTAssertEqual(kept(command: "").agentSlot, .none)
    XCTAssertEqual(kept(command: "").tabId, 7)
    XCTAssertEqual(
      kept(sessionId: "--unsafe").agent, AgentSession(command: "claude", sessionId: nil))
    XCTAssertEqual(kept(sessionId: "--unsafe").report?.state, "working")
    XCTAssertEqual(kept(state: "busy").agent?.sessionId, "s-1")
    XCTAssertNil(kept(state: "busy").report)
    XCTAssertEqual(kept(text: #"a\u001b[2J"#).report?.message?.text, "a[2J")
    XCTAssertEqual(kept().report?.stateChangedAt, Date(timeIntervalSinceReferenceDate: 60))
    for outOfRange in ["-1e20", "1e20", "1001"] {
      XCTAssertEqual(kept(changedAt: outOfRange).report?.stateChangedAt, receivedAt, outOfRange)
    }
  }
}
