import OrbeTestSupport
import XCTest

@testable import Orbe

final class GitHubCLITimeoutTests: OrbeTestCase {
  func testATimedOutCallReturnsWhileAGrandchildHoldsThePipes() throws {
    let fixture = try GitHangFixture()
    let gh = try fixture.installScript("gh", body: fixture.pipeHoldingBody)
    let clock = ManualClock()
    let cli = GitHubCLI(clock: clock.waits)
    var output: GitHubCLI.Output?
    DispatchQueue.global().async {
      let out = cli.runSync(gh, [], cwd: fixture.dir.path)
      DispatchQueue.main.async { output = out }
    }
    XCTAssertTrue(fixture.waitUntilHung(), "前提: 孫が pipe を握ったまま、gh が止まっている")

    let started = clock.now
    let deadline = try XCTUnwrap(
      clock.awaitSleeper(where: { $0.deadline != nil })?.deadline, "時間上限の期限で眠る")
    clock.advance(to: deadline)
    let grace = try XCTUnwrap(
      clock.awaitSleeper(where: { $0.deadline != nil })?.deadline,
      "打ち切った後、読み終わりを猶予の期限まで待つ（期限なしでは待たない）")
    XCTAssertLessThan(grace - clock.now, deadline - started, "猶予は、時間上限より短い")
    clock.advance(to: grace)
    pumpMain(until: { output != nil }, "猶予で返る")

    XCTAssertEqual(output?.failure, .timedOut)
    XCTAssertTrue(
      fixture.grandchildIsAlive(), "前提: 孫が pipe を握っていて、読み終わりは来ていない（猶予で返った）")
  }
}
