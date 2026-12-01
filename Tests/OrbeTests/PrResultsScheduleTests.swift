import XCTest

@testable import Orbe

/// 結果の定期の読み直しをいつするか（時刻を引数で渡す）: 実行中か待ちのチェックが在れば 15 秒、ほかは 60 秒、読みの失敗の後は
/// 60 秒、読まない条件。
///
/// 壊れると何が起きるか: CI が走っている間も「実行中」の数が 1 分遅れる・チェックが終わった PR や読めない PR を 15 秒ごとに
/// 問い合わせて回数制限の枠を使い続ける・Orbe が背後に在る間や PR の画面を閉じた後も問い合わせる・読んでいる間に次の読みを
/// 重ねる。
final class PrResultsScheduleTests: OrbeTestCase {
  private let start = Date(timeIntervalSinceReferenceDate: 0)

  private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

  /// 見ている者がいて前面の、まだ一度も答えが届いていない判断。
  private func watched() -> PrResultsSchedule {
    var schedule = PrResultsSchedule(isAppActive: true)
    schedule.isWatched = true
    return schedule
  }

  /// 実行中のチェックが `running` 件の結果。
  private func results(running: Int) -> Result<GitHubPullRequestResults, GitHubFailure> {
    var counts = GitHubPullRequestResults.CheckCounts()
    counts[.running] = running
    counts[.succeeded] = 1
    return .success(
      GitHubPullRequestResults(
        headCommit: "h", decision: nil, opinions: [], unreadOpinions: 0, checkCounts: counts,
        checks: [], unreadChecks: 0))
  }

  /// まだ答えが無ければすぐ読む。実行中か待ちのチェックが在れば答えから 15 秒、無ければ 60 秒で読み、過ぎていればすぐ読む。
  func testItReadsSoonerWhileChecksAreRunning() {
    var schedule = watched()
    XCTAssertEqual(schedule.delay(at: start), 0)

    schedule.readDidStart()
    schedule.readDidFinish(results(running: 1), at: start)
    XCTAssertEqual(schedule.delay(at: at(5)), 10)

    schedule.readDidStart()
    schedule.readDidFinish(results(running: 0), at: at(15))
    XCTAssertEqual(schedule.delay(at: at(15)), 60)
    XCTAssertEqual(schedule.delay(at: at(100)), 0, "過ぎていればすぐ")
  }

  /// 読みが失敗した後は、前の結果に実行中のチェックが在っても 60 秒。
  func testAFailedReadWaitsTheLongerInterval() {
    var schedule = watched()
    schedule.readDidStart()
    schedule.readDidFinish(results(running: 2), at: start)
    schedule.readDidStart()
    schedule.readDidFinish(.failure(.rateLimited), at: start)
    XCTAssertEqual(schedule.delay(at: start), 60)
  }

  /// 見ている者がいない・Orbe が背後・読んでいる間は読まない。
  func testItDoesNotReadUnwatchedInTheBackgroundOrWhileReading() {
    var schedule = watched()
    schedule.isWatched = false
    XCTAssertNil(schedule.delay(at: start), "見ている者がいない")

    schedule = watched()
    schedule.isAppActive = false
    XCTAssertNil(schedule.delay(at: start), "Orbe が背後")
    schedule.isAppActive = true
    XCTAssertEqual(schedule.delay(at: start), 0, "前面に戻れば読める")

    schedule.readDidStart()
    XCTAssertNil(schedule.delay(at: start), "読んでいる")
  }
}
