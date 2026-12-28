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
        report: AgentReport(state: "done", message: answer, stateChangedAt: dates[3])))
    XCTAssertEqual(stateEvent(wire.nextResponse())?["value"] as? String, "done", "途中の状態は流れない")
    XCTAssertEqual(wc.sessionLog.events.map(\.sessionId), ["s-1", "s-1", "s-2"])
    XCTAssertEqual(wc.sessionLog.events.map(\.closeReason), [nil, "clear", nil])
    XCTAssertEqual(wc.sessionLog.events.map(\.ts), Array(dates[..<3]), "報告した時刻で記録する")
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
