import Foundation
import OrbeTerminalWire

extension HostedTerminal {
  func addReport(_ report: Data, _ header: AgentHookReport.Header) {
    queue.async { [self] in
      guard !isClearFromOtherShell(header) else { return }
      // CLI は、端末に書いてから次の hook を動かす。両方が同時に届いていても、その順に並べる。
      process.readArrivedOutput()
      add(.hook(report))
    }
  }

  func removeAppliedReports(from receiver: any TerminalReceiver) {
    perform(for: receiver) { [self] in reports.removeOldestDelivery() }
  }

  func reportsSent(by receiver: any TerminalReceiver) {
    perform(for: receiver) { [self] in
      hasUnsentReports = false
      deliverNextReport()
    }
  }

  func add(_ report: TerminalReport) {
    guard process.isRunning else { return }
    reports.append(report)
    deliverNextReport()
  }

  // 画面側が受け取れない間に続けて届いても、送信待ちに積まない。
  private func deliverNextReport() {
    if receiver != nil, !hasUnsentReports { send(reports.deliver(upTo: 1)) }
  }

  func send(_ reports: [TerminalReport]) {
    guard !reports.isEmpty else { return }
    hasUnsentReports = true
    receiver?.receive(.reports(reports))
  }

  // 前のシェルから遅れて届くと、再開した会話の ID を消す。ほかの状態は、シェルが替わっても動き続けるプログラムも報告する。
  private func isClearFromOtherShell(_ header: AgentHookReport.Header) -> Bool {
    header.state == AgentHookReport.clearedState && process.isOtherShell(header.shellId)
  }
}
