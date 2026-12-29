import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestStateTests {
  private func results(failed: Int) -> GitHubPullRequestResults {
    var counts = GitHubPullRequestResults.CheckCounts()
    counts[.failed] = failed
    counts[.succeeded] = 1
    return GitHubPullRequestResults(
      headCommit: "h", decision: nil, opinions: [], unreadOpinions: 0, checkCounts: counts,
      checks: [], unreadChecks: 0)
  }

  func testResultsAreReadWithTheContentAndOnlyWhileWatched() {
    let state = PullRequestState.shared(for: key, source: gitHub.source)
    gitHub.content = .success(content())
    gitHub.results = .success(results(failed: 1))
    state.reload()
    XCTAssertEqual(gitHub.resultsReads, 0, "見ている者がいなければ読まない")

    gitHub.answersResultsAtOnce = false
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    state.reload()
    XCTAssertEqual(gitHub.resultsReads, 1)
    gitHub.answerResults()
    XCTAssertEqual(gitHub.resultsReads, 2, "終わった後の 1 回")
    gitHub.answerResults()
    XCTAssertEqual(gitHub.resultsReads, 2, "それより多くは読まない")
    XCTAssertEqual(state.results, results(failed: 1))
  }

  func testAFailedReadKeepsTheLastResultsUntilTheNextRead() {
    let state = watched()
    gitHub.content = .success(content())
    gitHub.results = .failure(.unreachable)
    state.reload()
    XCTAssertNil(state.results)
    XCTAssertEqual(state.resultsFailure, .unreachable)

    gitHub.results = .success(results(failed: 1))
    state.reload()
    XCTAssertEqual(state.results, results(failed: 1))
    XCTAssertNil(state.resultsFailure, "読めたら失敗が消える")

    gitHub.results = .failure(.rateLimited)
    state.reload()
    XCTAssertEqual(state.results, results(failed: 1), "前の結果は残る")
    XCTAssertEqual(state.resultsFailure, .rateLimited)
  }

  func testTheSameResultsChangeNothing() {
    let state = watched()
    gitHub.content = .success(content())
    gitHub.results = .success(results(failed: 1))
    state.reload()
    gitHub.answersResultsAtOnce = false
    let observer = CountingObserver()
    state.addObserver(observer)

    state.reload()
    var changes = observer.changes
    gitHub.answerResults()
    XCTAssertEqual(observer.changes, changes, "同じ答えでは知らせない")

    gitHub.results = .success(results(failed: 0))
    state.reload()
    changes = observer.changes
    gitHub.answerResults()
    XCTAssertEqual(observer.changes, changes + 1, "違う答えなら知らせる")
  }

  private func results(head: String) -> GitHubPullRequestResults {
    GitHubPullRequestResults(
      headCommit: head, decision: nil, opinions: [], unreadOpinions: 0,
      checkCounts: GitHubPullRequestResults.CheckCounts(), checks: [], unreadChecks: 0)
  }

  func testAnUnseenHeadInTheResultsRereadsTheContentOnce() {
    gitHub.content = .success(content(head: "a"))
    gitHub.results = .success(results(head: "b"))
    _ = watched()
    XCTAssertEqual(gitHub.contentReads, 2, "見始めの 1 回と、先頭 b に気づいた 1 回")
    XCTAssertEqual(gitHub.reviewReads, 2)
    XCTAssertEqual(gitHub.resultsReads, 2, "読み直しは reload を通るので、結果も読み直す")
  }

  func testAnOlderHeadInTheResultsRereadsNothing() {
    gitHub.content = .success(content(head: "a"))
    gitHub.results = .success(results(head: "a"))
    let state = watched()
    gitHub.content = .success(content(head: "b"))
    state.reload()
    XCTAssertEqual(gitHub.contentReads, 2, "見始めと、きっかけの 1 回ずつ")
  }

  func testTheResultsHeadWaitsForTheContentBeingRead() {
    gitHub.content = .success(content(head: "a"))
    gitHub.results = .success(results(head: "a"))
    let state = watched()
    gitHub.content = .success(content(head: "b"))
    gitHub.results = .success(results(head: "b"))
    gitHub.answersAtOnce = false
    state.reload()
    gitHub.answerContent()
    XCTAssertEqual(gitHub.contentReads, 2, "見始めと、きっかけの 1 回ずつ")
  }

  func testTheResultsHeadUnseenByTheContentBeingReadRereadsAfterIt() {
    gitHub.content = .success(content(head: "a"))
    gitHub.results = .success(results(head: "a"))
    let state = watched()
    gitHub.results = .success(results(head: "b"))
    gitHub.answersAtOnce = false
    state.reload()
    gitHub.answerContent()
    XCTAssertEqual(
      gitHub.contentReads, 3,
      "見始めの 1 回と、きっかけの 1 回と、中身の答えが先頭 a のまま届いた後に、結果の先頭 b に気づいた 1 回")
  }

  private func watched() -> PullRequestState {
    let state = PullRequestState.shared(for: key, source: gitHub.source)
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    return state
  }
}

@MainActor
private final class CountingObserver: PullRequestStateObserver {
  var changes = 0

  func pullRequestStateDidChange(_ state: PullRequestState) {
    changes += 1
  }
}
