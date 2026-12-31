import Foundation
import OrbeSound
import OrbeTerminalWire
import XCTest

@testable import Orbe

extension WindowControllerReportAgentTests {
  func testReportsArrivingTogetherShowOnlyTheLastStateAndRecordEveryConversation() throws {
    let (wc, tab) = try makeControllerAndTab()
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    armAgentStateWait(wire, id: 1, tabId: tab.id)
    let answer = AgentMessage(text: "応答", source: "tool")
    let reports = [
      AgentHookReport(agent: "claude", state: "waiting", sessionId: "s-1"),
      AgentHookReport(agent: "claude", state: "clear", reason: "clear"),
      AgentHookReport(agent: "claude", state: "working", sessionId: "s-2"),
      AgentHookReport(agent: "claude", state: "done", message: answer),
      AgentHookReport(agent: "claude", state: "done"),
    ]
    let dates = reports.indices.map { Date(timeIntervalSince1970: 1_000_000_000 + Double($0)) }

    wc.deliverReports(
      zip(reports, dates).map { report, date in
        var report = report
        report.reportedAt = date
        return report
      }, to: tab)

    XCTAssertEqual(
      tab.terminalBody?.agentSlot,
      .live(
        session: AgentSession(command: "claude", sessionId: "s-2"),
        report: AgentReport(state: "done", message: .text(answer), stateChangedAt: dates[3])))
    XCTAssertEqual(stateEvent(wire.nextResponse())?["value"] as? String, "done", "途中の状態は流れない")
    XCTAssertEqual(wc.sessionLog.events.map(\.sessionId), ["s-1", "s-1", "s-2"])
    XCTAssertEqual(wc.sessionLog.events.map(\.closeReason), [nil, "clear", nil])
    XCTAssertEqual(wc.sessionLog.events.map(\.ts), Array(dates[..<3]), "報告した時刻で記録する")
  }

  func testReportsAndProgramStatusesArrivingTogetherAreAppliedAtTheirOwnTimes() throws {
    let start = Date(timeIntervalSince1970: 1_000_000_000)
    func hook(_ state: String, source: String? = nil, at seconds: Double) -> TerminalReport {
      var report = AgentHookReport(
        agent: "claude", state: state, message: AgentMessage(text: "文言", source: source))
      report.reportedAt = start + seconds
      return .hook(report.bytes)
    }
    func status(_ state: ProgramStatus.State, at seconds: Double) -> TerminalReport {
      .programStatus(
        ProgramStatus(state: state, app: "claude-code"), receivedAt: start + seconds)
    }
    let answered = [
      hook("working", at: 0), status(.blocked, at: 10), hook("done", at: 20),
      status(.working, at: 30),
    ]
    struct Case {
      let later: [TerminalReport]
      let state: String
      let since: Double
      let notified: Int
    }
    let cases = [
      Case(
        later: [hook("waiting", source: "notification", at: 35)], state: "working", since: 30,
        notified: 0),
      Case(
        later: [hook("waiting", source: "notification", at: 36)], state: "waiting", since: 36,
        notified: 1),
      Case(
        later: [status(.blocked, at: 40), hook("working", at: 41)], state: "waiting", since: 40,
        notified: 1),
      Case(
        later: [status(.blocked, at: 40), status(.clear, at: 50)], state: "idle", since: 50,
        notified: 0),
      Case(
        later: [status(.blocked, at: 40), .commandEnd(receivedAt: start + 50)], state: "idle",
        since: 50, notified: 0),
    ]
    let (wc, tab) = try makeControllerAndTab()
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    for item in cases {
      wc.deliverReports([AgentHookReport(agent: "claude", state: "clear")], to: tab)
      let played = sound.played.count

      wc.deliverReports(answered + item.later, to: tab)

      XCTAssertEqual(tab.agentState, item.state)
      XCTAssertEqual(tab.terminalBody?.agentReport?.stateChangedAt, start + item.since, item.state)
      XCTAssertEqual(sound.played.count - played, item.notified, "\(item.state) の通知")
    }
  }

  func testATurnContinuedByAnAddedPromptNotifiesOnceAtItsEnd() throws {
    let (wc, tab) = try makeControllerAndTab()
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    func status(_ state: ProgramStatus.State) -> TerminalReport {
      .programStatus(ProgramStatus(state: state, app: "claude-code"), receivedAt: nil)
    }
    func hook(_ state: String, _ reply: String? = nil) -> TerminalReport {
      .hook(
        AgentHookReport(
          agent: "claude", state: state,
          message: reply.map { AgentMessage(text: $0, source: "tool") }, response: reply
        ).bytes)
    }
    for report in [status(.working), hook("working"), hook("working")] {
      wc.deliverReports([report], to: tab)
    }
    armAgentStateWait(wire, id: 1, tabId: tab.id)

    for report in [hook("done", "1 つ目の応答"), hook("done", "最後の応答"), status(.done)] {
      XCTAssertEqual(sound.played, [])
      wc.deliverReports([report], to: tab)
    }

    XCTAssertEqual(sound.played.map(\.event), [.done])
    let event = stateEvent(wire.nextResponse())
    XCTAssertEqual(event?["value"] as? String, "done")
    XCTAssertEqual(event?["message"] as? String, "最後の応答")
  }

  func testReportsArrivingTogetherNotifyOnceWhenTheyEndNeedingAttention() throws {
    let (wc, tab) = try makeControllerAndTab()
    let sound = try XCTUnwrap(wc.soundPlayer as? SoundPlayerFake)
    let wire = ControlWire(target: nil)
    defer { wire.teardown() }
    let cases: [(states: [String], notified: [AgentSoundEvent])] = [
      (["done", "waiting", "working", "done"], [.done]),
      (["waiting", "waiting", "waiting"], []),
      (["working", "waiting", "working"], []),
    ]
    for (index, (states, notified)) in cases.enumerated() {
      let reports = states.map { AgentHookReport(agent: "claude", state: $0) }
      wc.deliverReports([reports[0]], to: tab)
      let played = sound.played.count
      armAgentStateWait(wire, id: index + 1, tabId: tab.id)

      wc.deliverReports(Array(reports[1...]), to: tab)

      XCTAssertEqual(sound.played.dropFirst(played).map(\.event), notified, "\(states)")
      wc.deliverReports([AgentHookReport(agent: "claude", state: "idle")], to: tab)
      XCTAssertEqual(
        stateEvent(wire.nextResponse())?["value"] as? String, "idle", "前と後の状態が同じ: \(states)")
    }
  }
}
