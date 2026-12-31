import Foundation
import OrbeTerminalWire

// 端末のタブのエージェント。
struct TerminalAgent: Equatable {
  var slot = AgentSlot.none
  var run: AgentRun?
  var raised = RaisedRequests()

  mutating func apply(
    _ report: TerminalReport, receivedAt: Date, holds: () -> Bool
  ) -> (applied: AgentSlot.Applied?, ended: [RaisedRequests.Ended]) {
    let ended = raised.apply(report, during: run, receivedAt: receivedAt, holds: holds)
    return (slot.apply(report, run: &run, receivedAt: receivedAt), ended)
  }

  mutating func end(leaving slot: AgentSlot) -> [RaisedRequests.Ended] {
    run = nil
    self.slot = slot
    return raised.endAll(.agentEnded)
  }

  mutating func reset() -> [RaisedRequests.Ended] {
    run = nil
    slot.updateReport { $0.reset() }
    return raised.endUnshown(.agentEnded, at: Date())
  }
}

extension TerminalAgent {
  // claude は、まだ画面に出していない確認を通知しない。
  var report: AgentReport? {
    guard var report = slot.report, let request = unshownRequest else { return slot.report }
    report.state = "waiting"
    report.message = .text(AgentMessage(text: request.report.heading ?? request.report.toolName))
    report.stateChangedAt = request.raisedAt
    return report
  }

  // タブの待ちに対応する確認。
  var awaitedRequest: RaisedRequest? {
    waitsForRequest ? unshownRequest ?? raised.awaited(during: run) : nil
  }

  // 確認の始まりを、待ちと別に報告するエージェントの待ち。
  var waitsForRequest: Bool {
    guard let command = slot.session?.command, report?.state == "waiting" else { return false }
    return AgentCatalog.profile(command)?.programStatus.decides == .hookGaps
  }

  // 対応する確認の無い待ちが始まった時刻。
  var uncoveredSince: Date? {
    guard waitsForRequest, unshownRequest == nil, let report = slot.report else { return nil }
    return raised.uncoveredSince(report, during: run)
  }

  // まだ出ていない確認があり、画面にほかの確認も無い。
  var awaitsScreen: Bool { raised.firstUnshown != nil && run?.phase != .waiting }

  // エージェント自身が待ちなら、その待ちを優先する。
  private var unshownRequest: RaisedRequest? {
    slot.report?.state == "waiting" ? nil : raised.firstUnshown
  }
}
