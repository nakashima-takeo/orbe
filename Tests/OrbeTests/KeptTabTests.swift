import OrbeTerminalWire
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
    "notifiedWait":{"state":"ended","at":59.5},"hasLeftInput":true,\
    "completion":{"message":{"text":"応答","source":"tool"}}},"notifiedWorking":true}
    """
  private static let publishedTurn = """
    {"agent":{"command":"codex","sessionId":"c-1"},\
    "report":{"state":"done","message":{"text":"上限","failed":true},"stateChangedAt":60.5,\
    "turn":{"hasConversation":true,\
    "completion":{"sessionId":"c-2","message":{"text":"応答","source":"tool"}},\
    "question":{"text":"質問",\
    "questions":[{"question":"質問","options":["はい"],"multiSelect":false}]},\
    "endedAt":59.5}}}
    """
  private static let questions = [
    AgentHookReport.Question(question: "質問", options: ["はい"], multiSelect: false)
  ]

  func testTheKeptValueKeepsThePublishedForm() throws {
    let waited = KeptTab(
      tabId: 7, workspaceId: UUID(uuidString: Self.workspace), cwd: "/usr/作業", openedByJob: true,
      agent: AgentSession(command: "claude", sessionId: "s-1"),
      report: AgentReport(
        state: "working", message: .text(AgentMessage(text: "文言", source: "tool")),
        stateChangedAt: Date(timeIntervalSince1970: 60.5),
        heldEnd: AgentReport.HeldEnd(
          message: .text(AgentMessage(text: "応答", source: "tool"))),
        hasLeftInput: true),
      run: AgentRun(phase: .working, waitEndedAt: Date(timeIntervalSince1970: 59.5)))
    let failed = KeptTab(
      agent: AgentSession(command: "codex", sessionId: "c-1"),
      report: AgentReport(
        state: "done", message: .turnFailed(detail: "上限"),
        stateChangedAt: Date(timeIntervalSince1970: 60.5), turn: Self.turn()))

    for (published, kept) in [(Self.published, waited), (Self.publishedTurn, failed)] {
      let content = try content(of: Data(published.utf8))
      XCTAssertEqual(try read(content.merging(["added": ["later": 1]]) { $1 }), kept)
      XCTAssertEqual(try self.content(of: kept.encoded()) as NSDictionary, content as NSDictionary)
    }
  }

  func testAnUnreadableItemIsLeftOutWithoutAffectingTheRest() throws {
    typealias Item = (path: [String], expected: (inout KeptTab) -> Void)
    func dropReport(_ kept: inout KeptTab) {
      (kept.report, kept.run) = (nil, AgentRun(phase: .working))
    }
    func dropAgent(_ kept: inout KeptTab) {
      kept.agent = nil
      dropReport(&kept)
    }
    let items: [Item] = [
      (["tab"], { $0.tabId = nil }), (["workspace"], { $0.workspaceId = nil }),
      (["cwd"], { $0.cwd = nil }), (["openedByJob"], { $0.openedByJob = nil }),
      (["agent"], dropAgent), (["agent", "command"], dropAgent),
      (["agent", "sessionId"], { $0.agent = AgentSession(command: "claude", sessionId: nil) }),
      (["report"], dropReport), (["report", "state"], dropReport),
      (["report", "message"], { $0.report?.message = nil }),
      (["report", "message", "text"], { $0.report?.message = nil }),
      (["report", "message", "source"], { $0.report?.message = .text(AgentMessage(text: "文言")) }),
      (["report", "stateChangedAt"], { $0.report?.stateChangedAt = Self.receivedAt }),
      (["report", "notifiedWait"], { $0.run?.waitEndedAt = nil }),
      (["report", "notifiedWait", "state"], { $0.run?.waitEndedAt = nil }),
      (["report", "notifiedWait", "at"], { $0.run?.waitEndedAt = Self.receivedAt }),
      (["report", "completion"], { $0.report?.heldEnd = nil }),
      (["report", "completion", "message"], { $0.report?.heldEnd?.message = nil }),
      (["report", "hasLeftInput"], { $0.report?.hasLeftInput = false }),
      (["notifiedWorking"], { $0.run?.phase = .ended }),
    ]
    let turnItems: [Item] = [
      (["report", "message", "text"], { $0.report?.message = .turnFailed(detail: nil) }),
      (["report", "message", "failed"], { $0.report?.message = .text(AgentMessage(text: "上限")) }),
      (["report", "turn"], { $0.report?.turn = nil }),
      (["report", "turn", "hasConversation"], { $0.report?.turn?.hasConversation = false }),
      (["report", "turn", "completion"], { $0.report?.turn?.completion = nil }),
      (
        ["report", "turn", "completion", "sessionId"],
        { $0.report?.turn?.completion?.sessionId = nil }
      ),
      (
        ["report", "turn", "completion", "message"],
        { $0.report?.turn?.completion?.message = nil }
      ),
      (["report", "turn", "question"], { $0.report?.turn?.question = nil }),
      (
        ["report", "turn", "question", "questions"],
        { $0.report?.turn?.question = AgentMessage(text: "質問") }
      ),
      (["report", "turn", "endedAt"], { $0.report?.turn?.endedAt = nil }),
    ]
    for (published, items) in [(Self.published, items), (Self.publishedTurn, turnItems)] {
      let content = try content(of: Data(published.utf8))
      let kept = try read(content)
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
      try kept("report", "message", "text", as: "a\u{1b}[2J").report?.message,
      .text(AgentMessage(text: "a[2J", source: "tool")))
    XCTAssertEqual(
      try kept("report", "completion", "message", "text", as: "a\u{1b}[2J").report?.heldEnd?
        .message,
      .text(AgentMessage(text: "a[2J", source: "tool")))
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

  func testOnlyThePartsOfATurnThatBreakTheRulesOfAReportAreDropped() throws {
    let content = try content(of: Data(Self.publishedTurn.utf8))
    func report(_ path: String..., as value: Any) throws -> AgentReport? {
      try read(replacing(path[...], in: content, with: value)).report
    }

    XCTAssertNil(
      try report("agent", "command", as: "claude")?.turn, "hook の報告が状態を決める CLI に、ターンを残さない")
    XCTAssertEqual(
      try report("report", "message", "text", as: "a\u{1b}[2J")?.message,
      .turnFailed(detail: "a[2J"))
    XCTAssertEqual(
      try report("report", "turn", "completion", "sessionId", as: "--unsafe")?.turn,
      Self.turn { $0.completion?.sessionId = nil })
    XCTAssertEqual(
      try report("report", "turn", "completion", "message", "text", as: "a\u{1b}[2J")?.turn,
      Self.turn { $0.completion?.message = AgentMessage(text: "a[2J", source: "tool") })
    XCTAssertEqual(
      try report("report", "turn", "question", "text", as: "a\u{1b}[2J")?.turn,
      Self.turn { $0.question = AgentMessage(text: "a[2J", questions: Self.questions) })
    XCTAssertEqual(
      try report("report", "turn", "endedAt", as: 1001)?.turn,
      Self.turn { $0.endedAt = Self.receivedAt })
  }

  func testARunReturnsAsFarAsTheReportAgreesWithIt() throws {
    let end = Self.receivedAt - 1
    func returned(_ run: AgentRun, reportedAs state: String?) throws -> AgentRun? {
      var kept = KeptTab(run: run)
      if let state {
        kept.agent = AgentSession(command: "claude", sessionId: nil)
        kept.report = AgentReport(state: state, stateChangedAt: end)
      }
      return KeptTab(try kept.encoded(), receivedAt: Self.receivedAt).run
    }

    XCTAssertEqual(
      try returned(AgentRun(phase: .waiting, endedAt: end), reportedAs: "waiting"),
      AgentRun(phase: .waiting))
    XCTAssertNil(try returned(AgentRun(phase: .waiting), reportedAs: "working"))
    XCTAssertEqual(
      try returned(AgentRun(phase: .working, endedAt: end), reportedAs: "working"),
      AgentRun(phase: .working))
    XCTAssertEqual(
      try returned(AgentRun(phase: .working), reportedAs: nil), AgentRun(phase: .working))
    XCTAssertNil(try returned(AgentRun(phase: .ended, endedAt: end), reportedAs: "done"))
    XCTAssertEqual(
      try returned(
        AgentRun(phase: .ended, waitEndedAt: Self.receivedAt + 1, endedAt: end), reportedAs: "done"),
      AgentRun(phase: .ended, waitEndedAt: Self.receivedAt))
  }

  func testTheFailureOfAResponseStillHeldIsKept() throws {
    let kept = KeptTab(
      agent: AgentSession(command: "claude", sessionId: "s-1"),
      report: AgentReport(
        state: "working", stateChangedAt: Self.receivedAt,
        heldEnd: AgentReport.HeldEnd(message: .turnFailed(detail: "API Error"))))

    XCTAssertEqual(KeptTab(try kept.encoded(), receivedAt: Self.receivedAt), kept)
  }

  func testQuestionsAreDroppedBeforeTheMessageIsShortened() throws {
    func kept(_ message: AgentMessage) -> KeptTab {
      KeptTab(
        agent: AgentSession(command: "agy", sessionId: "a-1"),
        report: AgentReport(
          state: "waiting", message: .text(message), stateChangedAt: Self.receivedAt,
          turn: AgentReport.Turn(question: message)))
    }
    let asked = kept(AgentMessage(text: "質問", source: "tool", questions: Self.questions))
    let whole = try asked.encoded()

    XCTAssertEqual(KeptTab(whole, receivedAt: Self.receivedAt), asked)
    XCTAssertEqual(
      KeptTab(try asked.encoded(within: whole.count - 1), receivedAt: Self.receivedAt),
      kept(AgentMessage(text: "質問", source: "tool")))
  }

  private static func turn(
    _ change: (inout AgentReport.Turn) -> Void = { _ in }
  ) -> AgentReport.Turn {
    var turn = AgentReport.Turn(
      hasConversation: true,
      completion: AgentReport.Completion(
        sessionId: "c-2", message: AgentMessage(text: "応答", source: "tool")),
      question: AgentMessage(text: "質問", questions: questions),
      endedAt: Date(timeIntervalSince1970: 59.5))
    change(&turn)
    return turn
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
