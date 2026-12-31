import OrbeTerminalWire
import XCTest

@testable import Orbe

final class KeptRequestsTests: OrbeTestCase {
  private typealias Content = [String: Any]

  private static let receivedAt = Date(timeIntervalSince1970: 1000)
  private static let one = "0B5E4C3A-0000-4000-8000-000000000001"
  private static let two = "0B5E4C3A-0000-4000-8000-000000000002"
  private static let published = """
    {"requests":{"raised":[\
    {"agent":"claude","request":{"id":"\(one)","sessionId":"s-1","toolName":"Bash",\
    "subject":"touch one.txt","raisedAt":60.5},"endsWithNotice":true},\
    {"agent":"claude","request":{"id":"\(two)","sessionId":"s-2","toolName":"ExitPlanMode",\
    "background":{"cwd":"/usr/作業"},"tmux":true,"raisedAt":61},"endsWithNotice":false}],\
    "notice":"approve Bash: touch one.txt",\
    "wait":{"sessionId":"s-1","since":59.5,"hasRequest":true}}}
    """

  private static func date(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

  private static let requests = RaisedRequests(
    requests: [
      RaisedRequest(
        .raised(one, subject: "touch one.txt", at: date(60.5)), of: "claude",
        endsWithNotice: true, receivedAt: receivedAt),
      RaisedRequest(
        .raised(
          two, sessionId: "s-2", toolName: "ExitPlanMode", background: "/usr/作業", isInTmux: true,
          at: date(61)), of: "claude", endsWithNotice: false, receivedAt: receivedAt),
    ], notice: "approve Bash: touch one.txt",
    reportedWait: RaisedRequests.ReportedWait(
      sessionId: "s-1", since: date(59.5), hasRequest: true))

  func testTheKeptValueKeepsThePublishedForm() throws {
    let content = try content(of: Data(Self.published.utf8))
    XCTAssertEqual(try read(content), Self.requests)
    XCTAssertEqual(
      try self.content(of: KeptTab(requests: Self.requests).encoded()) as NSDictionary,
      content as NSDictionary)
    XCTAssertNil(try self.content(of: KeptTab().encoded())["requests"])
  }

  func testOnlyTheUnreadablePartsAreLeftOut() throws {
    let content = try XCTUnwrap(
      content(of: Data(Self.published.utf8))["requests"] as? Content)
    let raised = try XCTUnwrap(content["raised"] as? [Content])
    func requests(_ changes: Content) throws -> RaisedRequests {
      try read(["requests": content.merging(changes) { $1 }])
    }
    func ids(changingTheFirst key: String, to value: Any) throws -> [String] {
      let request = try XCTUnwrap(raised[0]["request"] as? Content)
      let changed = raised[0].merging(["request": request.merging([key: value]) { $1 }]) { $1 }
      return try requests(["raised": [changed, raised[1]]]).requests.map(\.id)
    }

    XCTAssertEqual(try requests(["added": 1]), Self.requests)
    for (key, value) in [("id", "r-1"), ("sessionId", "--unsafe"), ("toolName", 1)]
      as [(String, Any)]
    {
      XCTAssertEqual(try ids(changingTheFirst: key, to: value), [Self.two], key)
    }
    for unreadable in [[1], ["1"], [Content()]] as [[Any]] {
      XCTAssertEqual(
        try requests(["raised": unreadable + [raised[1]]]).requests.map(\.id), [Self.two])
    }
    XCTAssertEqual(
      try requests(["raised": raised + raised]).requests.map(\.id), [Self.one, Self.two],
      "同じ ID は 2 つ入れない")
    XCTAssertEqual(try requests(["raised": 1]).requests, [])
    XCTAssertEqual(try requests(["raised": 1]).notice, Self.requests.notice)
    XCTAssertEqual(try requests(["notice": "a\u{1b}[2J"]).notice, "a[2J")
    XCTAssertEqual(try requests(["notice": ""]).notice, "", "文言の無い待ち")
    XCTAssertNil(try requests(["wait": 1]).reportedWait)
    let wait: Content = ["sessionId": "--unsafe", "since": 1001]
    XCTAssertEqual(
      try requests(["wait": wait]).reportedWait,
      RaisedRequests.ReportedWait(sessionId: nil, since: Self.receivedAt, hasRequest: false))
  }

  func testRequestsAreDroppedAfterTheReportAndBeforeTheFolder() throws {
    let agent = AgentSession(command: "claude", sessionId: "s-1")
    let kept = KeptTab(
      cwd: "/usr/作業", agent: agent,
      report: AgentReport(state: "waiting", stateChangedAt: Self.date(60)), requests: Self.requests)
    var withoutReport = kept
    withoutReport.report = nil
    let limit = try withoutReport.encoded().count
    XCTAssertEqual(
      KeptTab(try kept.encoded(within: limit), receivedAt: Self.receivedAt), withoutReport)
    XCTAssertEqual(
      KeptTab(try kept.encoded(within: limit - 1), receivedAt: Self.receivedAt),
      KeptTab(cwd: "/usr/作業", agent: agent))
  }

  private func read(_ content: Content) throws -> RaisedRequests {
    KeptTab(try JSONSerialization.data(withJSONObject: content), receivedAt: Self.receivedAt)
      .requests
  }

  private func content(of data: Data) throws -> Content {
    try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Content)
  }
}
