import Foundation
import OrbeTerminalWire

// 端末のタブのエージェント。
struct TerminalAgent: Equatable {
  var slot = AgentSlot.none
  var run: AgentRun?
  var raised = RaisedRequests()
  // 入力欄でターンが失敗でなく完了し、次がまだ始まっていない。既読にしても変わらない。
  private(set) var hasCompletedTurn = false

  init() {}

  init(_ kept: KeptTab) {
    (slot, run, raised) = (kept.agentSlot, kept.run, kept.requests)
    hasCompletedTurn = slot.report?.hasSucceeded == true && isBetweenTurns
  }

  mutating func apply(
    _ report: TerminalReport, receivedAt: Date, holds: () -> Bool
  ) -> (applied: AgentSlot.Applied?, ended: [RaisedRequests.Ended]) {
    let prior = self
    let ended = raised.apply(report, during: run, receivedAt: receivedAt, holds: holds)
    let applied = slot.apply(report, run: &run, receivedAt: receivedAt)
    followTurn(after: prior)
    return (applied, ended)
  }

  private mutating func followTurn(after prior: TerminalAgent) {
    guard let report = slot.report, slot.identity == prior.slot.identity, isBetweenTurns else {
      hasCompletedTurn = false
      return
    }
    if prior.isInTurn || report.hasFailed { hasCompletedTurn = report.hasSucceeded }
  }

  private var isInTurn: Bool { slot.report?.isRunning == true || run?.isOngoing == true }

  // 入力欄を離れた後は、同じタブで、ID がまだ届いていない別の会話を開いていることがある。
  private var isBetweenTurns: Bool { !isInTurn && slot.report?.hasLeftInput != true }

  mutating func beginNextTurn() {
    hasCompletedTurn = false
    markRead()
  }

  mutating func markRead() {
    slot.updateReport { if $0.state == "done" { $0.state = "idle" } }
  }

  mutating func end(leaving slot: AgentSlot) -> [RaisedRequests.Ended] {
    run = nil
    hasCompletedTurn = false
    self.slot = slot
    return raised.endAll(.agentEnded)
  }

  mutating func reset() -> [RaisedRequests.Ended] {
    run = nil
    hasCompletedTurn = false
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
