import OrbeTestSupport
import XCTest

@testable import Orbe

/// レビューのやりとりの gh の呼び出しの時間上限。
extension GitHubCLIReviewTests {
  /// 偽 `gh` の、その種類の k 回目の呼び出しが、合図を待ちに入るまで待つ。
  private func awaitGate(_ kind: String, _ k: Int) -> Bool {
    let waiting = dir.appendingPathComponent("\(kind).waiting.\(k)").path
    return waitUntil(10) { FileManager.default.fileExists(atPath: waiting) }
  }

  /// 書き込みは読みより長く待つ。上限を越えた書き込みは時間切れの失敗。上限の長さは、本番の定数を書き写さず、眠った待ち手の期限から
  /// 読む（眠ってから時刻は進めていないので、期限 − いま が上限）。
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
