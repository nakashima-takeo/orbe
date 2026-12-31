import Foundation
import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import OrbeTerminalHost

extension HostConnectionTests {
  func testReportsAreHandedOverInOrderUntilAScreenAnswersThatTheyAreApplied() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let launching = try host.peer()
    launching.send(.launch(.echo, as: id))
    pumpMain(until: { launching.isAttached }, "起動する")
    launching.close()
    let waiting = try ["working", "waiting"].map { try report($0, to: id) }
    for report in waiting { try HostReporter.send(report, to: host.reportSocket) }
    var tooLong = try report("idle", to: id)
    tooLong += Data(repeating: 0x20, count: AgentHookReport.sizeLimit + 1 - tooLong.count)
    // 混んだ Mac では、書き終える前に、読み取りの期限で閉じられることがある。
    try? HostReporter.send(tooLong, to: host.reportSocket)

    let unanswering = try screen(of: id, on: host)
    XCTAssertEqual(
      unanswering.reports, [waiting.map(TerminalReport.hook)], "画面側がいない間の報告のうち、上限を超えないもの")
    let state = try XCTUnwrap(
      unanswering.messages.firstIndex { if case .state = $0 { true } else { false } })
    XCTAssertEqual(
      Array(unanswering.messages[..<state]).reports, [waiting.map(TerminalReport.hook)],
      "今の状態より先に届く")
    let live = try report("done", to: id)
    try HostReporter.send(live, to: host.reportSocket)
    waitUntilHandled(by: unanswering)
    XCTAssertEqual(unanswering.reports.count, 1, "前の 1 通に答えるまで、次を渡さない")

    let answering = try screen(of: id, on: host)
    XCTAssertEqual(
      answering.reports, [(waiting + [live]).map(TerminalReport.hook)], "前の画面側が答えていない報告")
    let last = try report("idle", to: id)
    try HostReporter.send(last, to: host.reportSocket)
    answering.send(.reportsApplied)
    pumpMain(until: { answering.reports.count == 2 }, "答えると、次が届く")

    XCTAssertEqual(try screen(of: id, on: host).reports, [[.hook(last)]], "答えた 1 通の分だけが消える")
  }

  func testOnlyReportsFromTheUserOfTheHostAreTaken() throws {
    for (user, expected) in [(geteuid(), 1), (geteuid() + 1, 0)] {
      let folder = TestScratch.caseDir.appendingPathComponent("\(expected)", isDirectory: true)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let host = try TestTerminalHost(at: folder, allowedUser: user)
      addTeardownBlock { host.stop() }
      let id = host.newID()
      guard case .launch(let request) = ScreenMessage.launch(.echo, as: id) else {
        return XCTFail("起動の要求を作れない")
      }
      let terminal = try host.server.launch(request, input: [])

      let report = try report("working", to: id)
      do {
        try HostReporter.send(report, to: host.reportSocket)
      } catch let error as CocoaError where user != geteuid() {
        // 許可していない利用者の接続は、報告を書き込む前に閉じられることがある。
        let code = (error.underlying as? POSIXError)?.code
        XCTAssertTrue(
          code == .EPIPE || code == .ENOTCONN, "接続が閉じられたことを表さない: \(code?.rawValue ?? 0) \(error)")
      }

      let suspended = try XCTUnwrap(terminal.suspend(until: .now() + 20))
      defer { suspended.resume() }
      let kept = try XCTUnwrap(suspended.handover(id, as: nil))
      XCTAssertEqual(kept.reports.count, expected, "受け付ける利用者: \(user)")
    }
  }

  func testReportsForAScreenThatDoesNotReadAreKeptOnlyUpToTheLimit() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let screen = try screen(of: id, on: host, launching: .echo)
    let reports = try (0..<8).map { index in
      try report("working", to: id) + Data(repeating: 0x20, count: 900 * 1024 + index)
    }

    screen.answerReports()
    screen.stopReading()
    for report in reports { try HostReporter.send(report, to: host.reportSocket) }
    screen.startReading()
    pumpMain(
      until: { screen.reports.last?.last == reports.last.map(TerminalReport.hook) }, "最後の報告が届く")

    XCTAssertLessThan(
      screen.reports.joined().count, reports.count, "上限を超えた古い報告まで、送信待ちに残した")
  }

  func testReportsAreReadOneAtATimeInTheOrderTheirSendersConnected() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let peer = try host.peer()
    peer.send(.launch(.echo, as: id))
    pumpMain(until: { peer.isAttached }, "起動する")
    peer.answerReports()
    let reports = try ["working", "waiting", "done", "idle"].map { try report($0, to: id) }

    let slow = try HostReporter(to: host.reportSocket)
    try slow.write(reports[0].prefix(10))
    let next = try HostReporter(to: host.reportSocket)
    try next.write(reports[1])
    next.finish()
    try slow.write(reports[0].dropFirst(10))
    slow.finish()
    let unfinished = try HostReporter(to: host.reportSocket)
    try unfinished.write(reports[2].prefix(10))
    try HostReporter.send(reports[3], to: host.reportSocket)
    pumpMain(until: { peer.reports.count == 3 }, "届いた報告: \(peer.reports.count) 件")

    XCTAssertEqual(peer.reports, [reports[0], reports[1], reports[3]].map { [.hook($0)] })
    withExtendedLifetime(unfinished) {}
  }

  func testTheConnectionOfAReportClosesOnlyAfterTheReportIsInLine() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let screen = try screen(of: id, on: host, launching: .echo)
    let report = try report("done", to: id)
    let reporter = try HostReporter(to: host.reportSocket)
    let suspended = try XCTUnwrap(host.server.terminal(id).suspend(until: .now() + 20))

    try reporter.write(report)
    reporter.finish()
    try HostReporter.send(self.report("done", to: host.newID()), to: host.reportSocket)
    XCTAssertFalse(reporter.isTaken, "次の報告まで読み終えても、端末の列に並ぶまでは閉じない")

    suspended.resume()
    reporter.waitUntilTaken()
    waitUntilHandled(by: screen)
    XCTAssertEqual(screen.reports, [[.hook(report)]])
  }

  func testOnlyAClearFromAnotherShellAndAReportWithoutATerminalAreLeftOut() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let screens = try [id, host.newID()].map { id in
      var launch = ShellLaunch.sh("echo \"id $ORBE_SHELL_ID;\"; exec cat")
      launch.environment.append(Array("ORBE_SHELL_ID=given".utf8))
      return try screen(of: id, on: host, launching: launch)
    }
    let shells = try screens.map { screen in
      pumpMain(until: { screen.shellId != nil }, "画面: \(screen.text)")
      return try XCTUnwrap(screen.shellId)
    }
    XCTAssertEqual(Set(shells + ["given"]).count, 3, "起動ごとに違う識別子: \(shells)")

    screens[0].answerReports()
    let leftOut = try [
      report("clear", to: id, from: shells[1]), Data("{".utf8), Data(#"{"state":"working"}"#.utf8),
      Data(#"{"terminal":"\#(id.rawValue)"}"#.utf8),
    ]
    let accepted = try [
      report("clear", to: id, from: shells[0]), report("working", to: id, from: shells[1]),
      report("clear", to: id),
      Data(#"{"terminal":\#(id.rawValue),"shellId":{},"state":{}}"#.utf8),
    ]
    for report in leftOut + accepted { try HostReporter.send(report, to: host.reportSocket) }
    pumpMain(until: { screens[0].reports.count == accepted.count }, "受け取る報告が届く")

    XCTAssertEqual(screens[0].reports, accepted.map { [.hook($0)] })
  }

  func testTheRemainingReportsPrecedeTheEndTogetherUnlessTheShellWasAskedToStop() throws {
    let host = try startTerminalHost()
    for isStopped in [false, true] {
      let id = host.newID()
      let gate = TestScratch.caseDir.appendingPathComponent("gate-\(id.rawValue)")
      let wait = "trap '' HUP; echo ready; until [ -e '\(gate.path)' ]; do sleep 0.05; done"
      let screen = try screen(of: id, on: host, launching: .sh(wait))
      pumpMain(until: { screen.text.contains("ready") }, "画面: \(screen.text)")
      if isStopped {
        screen.send(.stop)
        waitUntilHandled(by: screen)
      }

      let sent = try ["working", "waiting", "clear"].map { try report($0, to: id) }
      for report in sent { try HostReporter.send(report, to: host.reportSocket) }
      try Data().write(to: gate)
      pumpMain(until: { !screen.exits.isEmpty }, "シェルの終了が届く")

      let messages = screen.messages
      let end = try XCTUnwrap(screen.exits.first.flatMap { messages.firstIndex(of: .exited($0)) })
      XCTAssertEqual(
        Array(messages[..<end]).reports,
        isStopped ? [] : [[.hook(sent[0])], sent.dropFirst().map(TerminalReport.hook)],
        "停止を頼んだ: \(isStopped)")
    }
  }

  func report(
    _ state: String, to id: TerminalID, from shell: String? = nil
  ) throws -> Data {
    var content: [String: Any] = ["terminal": id.rawValue, "state": state, "added": ["later": 1]]
    content["shellId"] = shell
    return try JSONSerialization.data(withJSONObject: content)
  }

  private func screen(
    of id: TerminalID, on host: TestTerminalHost, launching launch: ShellLaunch? = nil
  ) throws -> HostPeer {
    let peer = try host.peer()
    peer.send(launch.map { .launch($0, as: id) } ?? .open(id))
    peer.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    waitUntilHandled(by: peer)
    return peer
  }

  func waitUntilHandled(by peer: HostPeer) {
    let answered = peer.messages.count { $0 == .textEnd }
    peer.send(.readText(scrollback: false))
    pumpMain(
      until: { peer.messages.count { $0 == .textEnd } > answered }, "それまでの要求と報告を、端末が処理する")
  }
}

extension HostPeer {
  var shellId: String? { text.firstMatch(of: #/id (\S+);/#).map { String($0.1) } }
}
