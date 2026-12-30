import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import OrbeTerminalHost

extension HostedTerminalTests {
  private static let blocked = "\u{1b}]7501;state=blocked:kind=permission:app=claude-code\u{1b}\\"
  private static let commandEnd = "\u{1b}]133;D\u{7}"
  private static let fullReset = "\u{1b}c"

  func testAProgramAskingForStatusSupportIsAnsweredOnceAndOnlyWholeConversationsAreReported() throws
  {
    let probe = try TerminalProbe(named: "host")
    let shell = try host(.sh("exec \(probe.command)"))
    try probe.waitUntilReady()
    let started = Date()
    let part = "\u{1b}]7501;state=blocked:id=agent-1:app=claude-code\u{1b}\\"
    func twice(_ output: String) -> String { output + output }

    let answer = try probe.ask(
      "\u{1b}]7501;?\u{1b}\\" + twice(Self.commandEnd) + twice(Self.fullReset) + part
        + Self.blocked + part + twice(Self.commandEnd) + Self.blocked + twice(Self.fullReset)
        + twice(Self.commandEnd),
      typing: shell.type)

    XCTAssertTrue(answer.reply.hasPrefix("\u{1b}]7501;?"), answer.reply.debugDescription)
    XCTAssertEqual(
      answer.reply.components(separatedBy: "\u{1b}]7501;").count, 2, answer.reply.debugDescription)
    let blocked = TerminalReport.programStatus(
      ProgramStatus(state: .blocked, kind: .permission, app: "claude-code"), receivedAt: nil)
    let clear = TerminalReport.programStatus(ProgramStatus(state: .clear), receivedAt: nil)
    let reports = try shell.reports()
    XCTAssertEqual(
      reports.map(\.withoutTime),
      [blocked, .commandEnd(receivedAt: nil), blocked, clear, .commandEnd(receivedAt: nil)])
    for report in reports {
      switch report {
      case .programStatus(_, let receivedAt?), .commandEnd(let receivedAt?):
        XCTAssertTrue((started...Date()).contains(receivedAt), "端末ホストが受け取った時刻")
      default: XCTFail("時刻が無い")
      }
    }
  }

  func testAStatusStillWaitingIsClearedOnceByTheEndOfItsCommandAfterTheHandover() throws {
    let blocked = TerminalReport.programStatus(
      ProgramStatus(state: .blocked), receivedAt: Date(timeIntervalSince1970: 1))
    for encoding in [ScreenEncoding.snapshot, .vt] {
      for hasStatus in [true, false] {
        let original = try TerminalScreen(
          size: HostedShell.size, launchSettings: .fallback, settings: .fallback,
          workingDirectory: nil)
        Array(Self.blocked.utf8).withUnsafeBytes(original.process)
        let copy = Data(try XCTUnwrap(original.encoded(as: encoding)))
        let running = try RunningShell.launch(
          .sh("read line; printf '\\033]133;D\\007ended'; read line"), size: HostedShell.size)
        let file = try Handover(
          lock: -1, listener: -1, connection: nil, openFileLimit: nil,
          terminals: [
            TerminalHandover(
              id: TerminalID(1), shell: running, size: HostedShell.size,
              launchSettings: .fallback, settings: .fallback, title: nil,
              isTitleSetByProgram: false, workingDirectory: "/usr", reports: [blocked],
              hasStatusToClear: hasStatus, screen: .copied(encoding, copy))
          ]
        ).write()
        let received = try XCTUnwrap(Handover(readingFrom: file)?.terminals.first)
        let shell = try host { onEvent in try HostedTerminal.resume(received, onEvent: onEvent) }

        shell.type("\n")
        shell.waitForText("ended")

        XCTAssertEqual(
          try shell.reports().map(\.withoutTime),
          [blocked.withoutTime] + (hasStatus ? [.commandEnd(receivedAt: nil)] : []),
          "\(encoding)、待ちの有無: \(hasStatus)")
      }
    }
  }

  func testOutputAlreadyInTheTerminalPrecedesAReport() throws {
    let gate = TestScratch.caseDir.appendingPathComponent("gate")
    let written = TestScratch.caseDir.appendingPathComponent("written")
    let shell = try host(
      .sh(
        """
        until [ -e '\(gate.path)' ]; do sleep 0.05; done
        printf '\\033]7501;state=working\\033\\\\'; touch '\(written.path)'; read line
        """))
    let report = Data(#"{"terminal":1,"state":"done"}"#.utf8)
    let header = try XCTUnwrap(AgentHookReport.header(in: report))
    let suspended = try XCTUnwrap(shell.terminal.suspend(until: .now() + 20))
    shell.terminal.addReport(report, header) {}
    try Data().write(to: gate)
    pumpMain(until: { FileManager.default.fileExists(atPath: written.path) }, "端末に書く")

    suspended.resume()

    let reports = try shell.reports()
    XCTAssertEqual(reports.map(\.status?.state), [.working, nil])
    XCTAssertEqual(reports.last, .hook(report))
  }
}
