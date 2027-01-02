import Foundation
import OrbeTerminalWire

extension HostedTerminal {
  // completion は、並べ終えた後か、捨てると決めた後に呼ぶ。
  func addReport(
    _ report: Data, _ header: AgentHookReport.Header, completion: @escaping @Sendable () -> Void
  ) {
    queue.async { [self] in
      defer { completion() }
      guard !isClearFromOtherShell(header) else { return }
      // CLI は、端末に書いてから次の hook を動かす。両方が同時に届いていても、その順に並べる。
      process.readArrivedOutput()
      add(.hook(report))
    }
  }

  func removeAppliedReports(from sender: any TerminalReceiver) {
    performForMain(sender) { [self] in
      reports.removeDelivered()
      deliverNextReport()
    }
  }

  func add(_ report: TerminalReport) {
    guard process.isRunning else { return }
    reports.append(report)
    deliverNextReport()
  }

  // 答えを待たずに渡し続けると、画面側が反映できない間に、画面側のメモリに際限なく溜まる。
  private func deliverNextReport() {
    if viewers.main != nil, !reports.isAwaitingAnswer { send(reports.deliver(upTo: 1)) }
  }

  func send(_ reports: [TerminalReport]) {
    if !reports.isEmpty { viewers.main?.receiver.receive(.reports(reports)) }
  }

  // 前のシェルから遅れて届くと、再開した会話の ID を消す。ほかの状態は、シェルが替わっても動き続けるプログラムも報告する。
  private func isClearFromOtherShell(_ header: AgentHookReport.Header) -> Bool {
    header.state == AgentHookReport.clearedState && process.isOtherShell(header.shellId)
  }
}
