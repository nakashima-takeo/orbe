import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR ごとの状態が持つレビューとチェックの結果——PR の中身を読み直すきっかけで、見ている間だけ読み、読めなければ前の結果を
/// 残して失敗を持ち、前と同じ答えでは変化を知らせない。結果の読みがまだ見ていない PR の先頭を読んだら、中身とレビューの
/// やりとりと結果を 1 回だけ読み直す。レビューの送信の後の読み直しは `+Review` が、いつ定期に読むかは
/// `PrResultsScheduleTests` が守る。GitHub は差し替えの構造体が答える。
///
/// 壊れると何が起きるか: 誰も見ていない PR の結果を問い合わせる。読んでいる間の push で来た読み直しが捨てられ、push の前の
/// コミットのチェックの数と赤い点が次のきっかけまで残る。通信が切れた瞬間に概要の「状態」の 2 行が消える・回復しても失敗の札が
/// 残る。同じ答えが届くたびに概要と上のバーが描き直される。ほかの人の push の後も差分とスレッドが古い版のまま残る・GitHub の
/// 答えが食い違うたびに変更ファイルの全件を読み直し続ける・push の後の読み直しのたびに中身を 2 回読む。
extension PullRequestStateTests {
  /// 失敗 `failed` 件・成功 1 件のチェックの結果。
  private func results(failed: Int) -> GitHubPullRequestResults {
    var counts = GitHubPullRequestResults.CheckCounts()
    counts[.failed] = failed
    counts[.succeeded] = 1
    return GitHubPullRequestResults(
      headCommit: "h", decision: nil, opinions: [], unreadOpinions: 0, checkCounts: counts,
      checks: [], unreadChecks: 0)
  }

  /// PR の中身を読み直すきっかけで結果も読む。読んでいる間の読み直しは、終わった後に 1 回だけ行う。誰も見ていなければ読まない。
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

  /// 一度も読めずに失敗すれば、結果は無く失敗だけを持つ。読めた後の失敗では前の結果を残し、次に読めたら失敗が消える。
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

  /// 前に読めた結果と同じ答えでは、状態の変化を知らせない（描き直しを起こさない）。違う答えなら知らせる。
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

  /// 先頭のコミットが `head` の、チェックの無い結果。
  private func results(head: String) -> GitHubPullRequestResults {
    GitHubPullRequestResults(
      headCommit: head, decision: nil, opinions: [], unreadOpinions: 0,
      checkCounts: GitHubPullRequestResults.CheckCounts(), checks: [], unreadChecks: 0)
  }

  /// 結果が、中身と違うまだ見ていない先頭を読んだら、中身とレビューのやりとりと結果を読み直す。GitHub の中身の答えが
  /// 古いままでも、同じ先頭について読み直すのは 1 回だけ。
  func testAnUnseenHeadInTheResultsRereadsTheContentOnce() {
    gitHub.content = .success(content(head: "a"))
    gitHub.results = .success(results(head: "b"))
    _ = watched()
    XCTAssertEqual(gitHub.contentReads, 2, "見始めの 1 回と、先頭 b に気づいた 1 回")
    XCTAssertEqual(gitHub.reviewReads, 2)
    XCTAssertEqual(gitHub.resultsReads, 2, "読み直しは reload を通るので、結果も読み直す")
  }

  /// 結果のほうが古い答え（中身が先に新しい先頭を読んでいた）なら、前の先頭へ戻す読み直しを出さない。
  func testAnOlderHeadInTheResultsRereadsNothing() {
    gitHub.content = .success(content(head: "a"))
    gitHub.results = .success(results(head: "a"))
    let state = watched()
    gitHub.content = .success(content(head: "b"))
    state.reload()
    XCTAssertEqual(gitHub.contentReads, 2, "見始めと、きっかけの 1 回ずつ")
  }

  /// 中身を読んでいる間に届いた結果の先頭は、中身の答えが届いてから見比べる——中身が同じ先頭を読めば、読み直さない。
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

  /// 中身を読んでいる間に結果が中身と違う先頭を読み、中身の答えが古い先頭のままなら、中身の答えが届いてから読み直す。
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

/// 状態の変化の知らせを数える。
@MainActor
private final class CountingObserver: PullRequestStateObserver {
  var changes = 0

  func pullRequestStateDidChange(_ state: PullRequestState) {
    changes += 1
  }
}
