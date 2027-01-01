import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import XCTest

final class TerminalReportWireTests: OrbeTestCase {
  private typealias Content = [String: Any]

  func testProgramStatusesAndCommandEndsKeepThePublishedForm() throws {
    let published = """
      {"reports":[{"programStatus":{"state":"blocked","kind":"permission","app":"claude-code",\
      "message":"承認","receivedAt":1.5}},{"programStatus":{"state":"clear","receivedAt":2}},\
      {"commandEnd":{"receivedAt":3}}]}
      """
    let status = ProgramStatus(
      state: .blocked, kind: .permission, app: "claude-code", message: "承認")
    let reports: [TerminalReport] = [
      .programStatus(status, receivedAt: Date(timeIntervalSince1970: 1.5)),
      .programStatus(ProgramStatus(state: .clear), receivedAt: Date(timeIntervalSince1970: 2)),
      .commandEnd(receivedAt: Date(timeIntervalSince1970: 3)),
    ]

    XCTAssertEqual(read(published), .reports(reports))
    let written = try XCTUnwrap(HostMessage.reports(reports).frames.first?.payload)
    XCTAssertEqual(
      try content(of: Data(written)) as NSDictionary,
      try content(of: Data(published.utf8)) as NSDictionary)
  }

  func testAReportThatCannotBeReadIsSkippedWithoutAffectingTheRest() {
    let hook = TerminalReport.hook(Data("{}".utf8))
    for skipped in [
      "1", "{}", #"{"later":{}}"#, #"{"hook":1}"#, #"{"programStatus":{}}"#,
      #"{"programStatus":{"state":"later"}}"#, #"{"commandEnd":1}"#,
    ] {
      XCTAssertEqual(
        read(#"{"reports":[\#(skipped),{"hook":"e30="}]}"#), .reports([hook]), skipped)
    }
    let unreadableItems =
      #"{"state":"blocked","kind":"later","app":1,"message":1,"receivedAt":"1","later":1}"#
    XCTAssertEqual(
      read(
        #"{"reports":[{"programStatus":\#(unreadableItems)},{"commandEnd":{"receivedAt":"1"}}]}"#),
      .reports([
        .programStatus(ProgramStatus(state: .blocked), receivedAt: nil),
        .commandEnd(receivedAt: nil),
      ]))
  }

  func testAnAgentReportKeepsThePublishedFormAndLosesOnlyTheItemsItCannotRead() throws {
    let published = try content(
      of: Data(
        """
        {"terminal":7,"shellId":"shell-1","agent":"claude","state":"waiting","sessionId":"s-1",\
        "message":"続けますか","messageSource":"tool","reason":"logout","reportedAt":1000.5,\
        "completion":{"message":"応答"},"turnId":"t-1",\
        "prompt":{"text":"直して","truncated":false},\
        "response":{"text":"# 結果\\n済み","truncated":true},\
        "questions":[{"question":"色は？","options":["赤","青"],"multiSelect":true}],\
        "toolName":"AskUserQuestion","hasFailed":true}
        """.utf8))
    let report = AgentHookReport(
      terminal: TerminalID(7), shellId: "shell-1", agent: "claude", state: "waiting",
      sessionId: "s-1", message: "続けますか", messageSource: "tool", reason: "logout",
      reportedAt: Date(timeIntervalSince1970: 1000.5),
      completion: AgentHookReport.Completion(message: "応答"), turnId: "t-1",
      prompt: Passage("直して"), response: Passage("# 結果\n済み", truncated: true),
      questions: [.init(question: "色は？", options: ["赤", "青"], multiSelect: true)],
      toolName: "AskUserQuestion", hasFailed: true)
    XCTAssertEqual(agentReport(published.merging(["added": ["later": 1]]) { $1 }), report)
    XCTAssertEqual(try content(of: report.bytes) as NSDictionary, published as NSDictionary)

    for name in published.keys {
      let missing = published.filter { $0.key != name }
      for changed in [missing, published.merging([name: [1]]) { $1 }] {
        let read = agentReport(changed)
        if ["terminal", "agent", "state"].contains(name) {
          XCTAssertNil(read, name)
        } else {
          let kept = try content(of: XCTUnwrap(read, name).bytes)
          XCTAssertEqual(kept as NSDictionary, missing as NSDictionary, name)
        }
      }
    }

    var withoutReply = report
    withoutReply.completion = AgentHookReport.Completion(message: nil)
    XCTAssertEqual(
      AgentHookReport(withoutReply.bytes), withoutReply, "応答文が無くても、応答が終わったことは伝わる")
  }

  func testTheStartOfARequestKeepsThePublishedFormAndLosesOnlyTheItemsItCannotRead() throws {
    let request: Content = [
      "id": "0B5E4C3A-0000-4000-8000-000000000001", "sessionId": "s-1", "toolName": "Bash",
      "subject": "touch one.txt", "background": ["cwd": "/usr/作業"], "tmux": true,
      "subagentId": "a-1", "raisedAt": 1000.5,
    ]
    let published: Content = [
      "terminal": 7, "shellId": "shell-1", "agent": "claude", "request": request,
    ]
    let report = AgentRequestReport(
      terminal: TerminalID(7), shellId: "shell-1", agent: "claude",
      request: .init(
        id: "0B5E4C3A-0000-4000-8000-000000000001", sessionId: "s-1", toolName: "Bash",
        subject: "touch one.txt", background: .init(cwd: "/usr/作業"), isInTmux: true,
        subagentId: "a-1", raisedAt: Date(timeIntervalSince1970: 1000.5)))
    XCTAssertEqual(try requestReport(published.merging(["added": 1]) { $1 }), report)
    XCTAssertEqual(try content(of: report.bytes) as NSDictionary, published as NSDictionary)

    for name in published.keys {
      let read = try requestReport(published.filter { $0.key != name })
      XCTAssertEqual(read == nil, name != "shellId", name)
    }
    for name in request.keys {
      let missing = request.filter { $0.key != name }
      for changed in [missing, request.merging([name: [1]]) { $1 }] {
        let read = try requestReport(published.merging(["request": changed]) { $1 })
        if ["id", "sessionId", "toolName"].contains(name) {
          XCTAssertNil(read, name)
        } else {
          let kept = try content(of: XCTUnwrap(read, name).bytes)
          XCTAssertEqual(kept["request"] as? NSDictionary, missing as NSDictionary, name)
        }
      }
    }
  }

  func testAnOlderTerminalHostPassesTheStartOfARequestThatAnOlderOrbeSkips() throws {
    let report = AgentRequestReport(
      terminal: TerminalID(7), shellId: "shell-1", agent: "claude",
      request: .init(
        id: UUID().uuidString, sessionId: "s-1", toolName: "Bash", subject: nil, background: nil,
        isInTmux: false, subagentId: nil, raisedAt: nil))
    let header = try XCTUnwrap(AgentHookReport.header(in: report.bytes))
    XCTAssertEqual(header.terminal, TerminalID(7))
    XCTAssertEqual(header.shellId, "shell-1")
    XCTAssertNil(header.state)
    XCTAssertNil(AgentHookReport(report.bytes))
    XCTAssertNil(SubagentToolEndReport(report.bytes))
  }

  func testTheEndOfTheToolsOfASubagentKeepsThePublishedFormThatAnOlderOrbeSkips() throws {
    let end: Content = ["subagentId": "a-1", "endedAt": 1000.5]
    let published: Content = ["terminal": 7, "shellId": "shell-1", "toolEnd": end]
    let report = SubagentToolEndReport(
      terminal: TerminalID(7), shellId: "shell-1", subagentId: "a-1",
      endedAt: Date(timeIntervalSince1970: 1000.5))
    XCTAssertEqual(try content(of: report.bytes) as NSDictionary, published as NSDictionary)
    let added: Content = ["added": 1, "toolEnd": end.merging(["added": 1]) { $1 }]
    XCTAssertEqual(try toolEndReport(published.merging(added) { $1 }), report)
    for name in published.keys {
      let read = try toolEndReport(published.filter { $0.key != name })
      XCTAssertEqual(read == nil, name != "shellId", name)
    }
    for name in end.keys {
      let missing: Content = ["toolEnd": end.filter { $0.key != name }]
      XCTAssertNil(try toolEndReport(published.merging(missing) { $1 }), name)
    }

    let header = try XCTUnwrap(AgentHookReport.header(in: report.bytes))
    XCTAssertEqual([header.shellId, header.state], ["shell-1", nil])
    XCTAssertNil(AgentHookReport(report.bytes))
    XCTAssertNil(AgentRequestReport(report.bytes))
  }

  private func toolEndReport(_ content: Content) throws -> SubagentToolEndReport? {
    SubagentToolEndReport(try JSONSerialization.data(withJSONObject: content))
  }

  private func requestReport(_ content: Content) throws -> AgentRequestReport? {
    AgentRequestReport(try JSONSerialization.data(withJSONObject: content))
  }

  private func agentReport(_ content: Content) -> AgentHookReport? {
    (try? JSONSerialization.data(withJSONObject: content)).flatMap(AgentHookReport.init)
  }

  private func read(_ json: String) -> HostMessage? {
    HostMessage(Frame(kind: 146, payload: Array(json.utf8)))
  }

  private func content(of json: Data) throws -> Content {
    try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? Content)
  }
}
