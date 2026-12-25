import OrbeTestSupport
import XCTest

@testable import Orbe

extension GitHubCLIReviewTests {
  func testWritesWaitLongerThanReads() throws {
    let clock = ManualClock()
    let cli = GitHubCLI(clock: clock.waits)
    try serve("first.gate", "")
    var read: Result<GitHubPullRequestReview, GitHubFailure>?
    cli.pullRequestReview(id) { read = $0 }
    XCTAssertTrue(awaitGate("first", 1), "前提: 読みが gh の中で止まっている")
    let reading = try XCTUnwrap(
      clock.awaitSleeper(where: { $0.deadline != nil })?.deadline, "読みは上限の期限で眠る")
    let readLimit = reading - clock.now
    clock.advance(to: reading)
    pumpMain(until: { read != nil }, "読みが返る")
    XCTAssertEqual(read, .failure(.timedOut), "読みは読みの上限で打ち切る")

    try serve("resolve.gate", "")
    var written: GitHubReviewWriteResult?
    func resolve(pendingReview: String?) {
      written = nil
      cli.writeReview(
        .setResolved(thread: "T1", true), pullRequest: "PR_1", pendingReview: pendingReview,
        reviewedCommit: "seen"
      ) { written = $0 }
    }
    resolve(pendingReview: nil)
    XCTAssertTrue(awaitGate("resolve", 1), "前提: 書き込みが gh の中で止まっている")
    let writing = try XCTUnwrap(
      clock.awaitSleeper(where: { $0.deadline != nil }), "書き込みは上限の期限で眠る")
    clock.advance(by: readLimit)
    XCTAssertTrue(clock.isAsleep(writing), "読みの上限まで進めても、書き込みの待ち手は眠ったまま")
    try serve("resolve.open.1", "")
    pumpMain(until: { written != nil }, "書き込みが返る")
    XCTAssertEqual(written?.failure, nil)

    resolve(pendingReview: "R1")
    XCTAssertTrue(awaitGate("resolve", 2), "前提: 書き込みが gh の中で止まっている")
    let writeDeadline = try XCTUnwrap(
      clock.awaitSleeper(where: { $0.deadline != nil })?.deadline, "書き込みは上限の期限で眠る")
    clock.advance(to: writeDeadline)
    pumpMain(until: { written != nil }, "書き込みが返る")
    XCTAssertEqual(written, GitHubReviewWriteResult(pendingReview: "R1", failure: .timedOut))
  }
}
