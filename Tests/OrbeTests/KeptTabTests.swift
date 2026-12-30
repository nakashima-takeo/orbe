import XCTest

@testable import Orbe

final class KeptTabTests: OrbeTestCase {
  private typealias Content = [String: Any]

  private static let receivedAt = Date(timeIntervalSince1970: 1000)
  private static let workspace = "6F1B2C3D-0000-4000-8000-000000000001"
  private static let published = """
    {"tab":7,"workspace":"\(workspace)","cwd":"/usr/作業","openedByJob":true,\
    "agent":{"command":"claude","sessionId":"s-1"},\
    "report":{"state":"working","message":{"text":"文言","source":"tool"},"stateChangedAt":60.5,\
    "notifiedWait":{"state":"ended","at":59.5}},"endedTitle":"前の作業"}
    """

  func testTheKeptValueKeepsThePublishedForm() throws {
    let content = try content(of: Data(Self.published.utf8))
    let kept = KeptTab(
      tabId: 7, workspaceId: UUID(uuidString: Self.workspace), cwd: "/usr/作業", openedByJob: true,
      agent: AgentSession(command: "claude", sessionId: "s-1"),
      report: AgentReport(
        state: "working", message: AgentMessage(text: "文言", source: "tool"),
        stateChangedAt: Date(timeIntervalSince1970: 60.5),
        notifiedWait: .ended(at: Date(timeIntervalSince1970: 59.5))),
      endedTitle: "前の作業")

    XCTAssertEqual(try read(content.merging(["added": ["later": 1]]) { $1 }), kept)
    XCTAssertEqual(try self.content(of: kept.encoded()) as NSDictionary, content as NSDictionary)
  }

  func testAnUnreadableItemIsLeftOutWithoutAffectingTheRest() throws {
    let content = try content(of: Data(Self.published.utf8))
    let kept = try read(content)
    let items: [(path: [String], expected: (inout KeptTab) -> Void)] = [
      (["tab"], { $0.tabId = nil }), (["workspace"], { $0.workspaceId = nil }),
      (["cwd"], { $0.cwd = nil }), (["openedByJob"], { $0.openedByJob = nil }),
      (["agent"], { ($0.agent, $0.report) = (nil, nil) }),
      (["agent", "command"], { ($0.agent, $0.report) = (nil, nil) }),
      (["agent", "sessionId"], { $0.agent = AgentSession(command: "claude", sessionId: nil) }),
      (["report"], { $0.report = nil }), (["report", "state"], { $0.report = nil }),
      (["report", "message"], { $0.report?.message = nil }),
      (["report", "message", "text"], { $0.report?.message = nil }),
      (["report", "message", "source"], { $0.report?.message = AgentMessage(text: "文言") }),
      (["report", "stateChangedAt"], { $0.report?.stateChangedAt = Self.receivedAt }),
      (["report", "notifiedWait"], { $0.report?.notifiedWait = .none }),
      (["report", "notifiedWait", "state"], { $0.report?.notifiedWait = .none }),
      (
        ["report", "notifiedWait", "at"], { $0.report?.notifiedWait = .ended(at: Self.receivedAt) }
      ),
      (["endedTitle"], { $0.endedTitle = nil }),
    ]
    for (path, expect) in items {
      var expected = kept
      expect(&expected)
      for value in [nil, [Any]()] as [Any?] {
        XCTAssertEqual(
          try read(replacing(path[...], in: content, with: value)), expected,
          "\(path): \(value == nil ? "無い" : "型が違う")")
      }
    }
  }

  func testOnlyThePartsThatBreakTheRulesOfAReportAreDropped() throws {
    let content = try content(of: Data(Self.published.utf8))
    func kept(_ path: String..., as value: Any) throws -> KeptTab {
      try read(replacing(path[...], in: content, with: value))
    }

    XCTAssertEqual(try kept("agent", "command", as: "").agentSlot, .none)
    XCTAssertEqual(try kept("agent", "command", as: "").tabId, 7)
    let unsafe = try kept("agent", "sessionId", as: "--unsafe")
    XCTAssertEqual(unsafe.agent, AgentSession(command: "claude", sessionId: nil))
    XCTAssertEqual(unsafe.report?.state, "working")
    XCTAssertEqual(try kept("report", "state", as: "busy").agent?.sessionId, "s-1")
    XCTAssertNil(try kept("report", "state", as: "busy").report)
    XCTAssertEqual(
      try kept("report", "message", "text", as: "a\u{1b}[2J").report?.message?.text, "a[2J")
    for outOfRange in [-1e20, 1e20, 1001] {
      XCTAssertEqual(
        try kept("report", "stateChangedAt", as: outOfRange).report?.stateChangedAt,
        Self.receivedAt, "\(outOfRange)")
    }
    let longest = "/" + String(repeating: "a", count: 4095)
    XCTAssertEqual(try kept("cwd", as: longest).cwd, longest)
    for unusable in ["", "relative", "--option", "/usr\u{0}", "/usr\n", longest + "a"] {
      XCTAssertNil(try kept("cwd", as: unusable).cwd, unusable.debugDescription)
    }
  }

  func testAWaitKnownFromAProgramStatusIsKeptOnlyWhileTheTabWaits() throws {
    let end = Self.receivedAt - 1
    func report(_ state: String, _ wait: AgentReport.NotifiedWait) -> AgentReport {
      AgentReport(state: state, stateChangedAt: end, notifiedWait: wait)
    }
    for (report, read) in [
      (report("waiting", .waiting), AgentReport.NotifiedWait.waiting),
      (report("working", .waiting), .none), (report("waiting", .none), .none),
      (report("working", .ended(at: end)), .ended(at: end)),
      (report("done", .ended(at: Self.receivedAt + 1)), .ended(at: Self.receivedAt)),
    ] {
      let kept = KeptTab(
        agent: AgentSession(command: "claude", sessionId: nil), report: report)

      let returned = KeptTab(try kept.encoded(), receivedAt: Self.receivedAt)

      XCTAssertEqual(returned.report?.notifiedWait, read, "\(report)")
    }
  }

  private func read(_ content: Content) throws -> KeptTab {
    KeptTab(try JSONSerialization.data(withJSONObject: content), receivedAt: Self.receivedAt)
  }

  private func content(of data: Data) throws -> Content {
    try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Content)
  }

  private func replacing(
    _ path: ArraySlice<String>, in content: Content, with value: Any?
  ) -> Content {
    guard let name = path.first else { return content }
    var content = content
    content[name] =
      path.count == 1
      ? value : replacing(path.dropFirst(), in: content[name] as? Content ?? [:], with: value)
    return content
  }
}
