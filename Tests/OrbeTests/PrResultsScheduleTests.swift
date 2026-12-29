import XCTest

@testable import Orbe

final class PrResultsScheduleTests: OrbeTestCase {
  private let start = Date(timeIntervalSinceReferenceDate: 0)

  private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

  private func watched() -> PrResultsSchedule {
    var schedule = PrResultsSchedule(isAppActive: true)
    schedule.isWatched = true
    return schedule
  }

  private func results(running: Int) -> Result<GitHubPullRequestResults, GitHubFailure> {
    var counts = GitHubPullRequestResults.CheckCounts()
    counts[.running] = running
    counts[.succeeded] = 1
    return .success(
      GitHubPullRequestResults(
        headCommit: "h", decision: nil, opinions: [], unreadOpinions: 0, checkCounts: counts,
        checks: [], unreadChecks: 0))
  }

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

  func testAFailedReadWaitsTheLongerInterval() {
    var schedule = watched()
    schedule.readDidStart()
    schedule.readDidFinish(results(running: 2), at: start)
    schedule.readDidStart()
    schedule.readDidFinish(.failure(.rateLimited), at: start)
    XCTAssertEqual(schedule.delay(at: start), 60)
  }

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
