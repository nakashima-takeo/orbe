import OrbeTerminalCore
import OrbeTerminalWire
import OrbeTestSupport
import XCTest

@testable import OrbeTerminalHost

extension HostConnectionTests {
  func testAWaitIsReportedAgainWithoutEndingWhenTheScreenIsDiscarded() throws {
    let host = try startTerminalHost()
    let id = host.newID()
    let first = try host.peer()
    first.send(
      .launch(
        .sh(
          """
          read line; printf '\\033]7501;state=blocked\\033\\\\'
          read line; printf '\\033]133;D\\007'; read line
          """), as: id))
    first.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    first.type("shown\n")
    pumpMain(until: { first.reports.count == 1 }, "待ちの通知が届く")
    waitUntilHandled(by: first)

    let second = try host.peer()
    second.send(.open(id))
    second.send(.requestScreen(size: HostedShell.size, encoding: .vt))
    waitUntilHandled(by: second)

    XCTAssertFalse(second.text.contains("shown"), "前提: 映し終えなかった画面を捨てる")
    XCTAssertEqual(second.reports, first.reports)
    second.send(.reportsApplied)
    second.type("\n")
    pumpMain(until: { second.reports.count == 2 }, "コマンドの終わりが届く")
    XCTAssertEqual(
      second.reports.joined().map(\.withoutTime),
      [
        .programStatus(ProgramStatus(state: .blocked), receivedAt: nil),
        .commandEnd(receivedAt: nil),
      ]
    )
  }
}
