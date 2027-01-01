import OrbeTestSupport
import XCTest

@testable import Orbe

extension BranchPullRequestTests {
  func testAnInitialLookupFailureDoesNotOfferPullRequestCreation() {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    answers["feat"] = .gitHub(
      GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .failure(.reason("")))

    let pullRequest = watch()
    settled(pullRequest)

    XCTAssertEqual(pullRequest.answer, .unavailable(.failed(.reason(""))))
    XCTAssertTrue(publishedChecks.isEmpty)
  }

  func testARepositoryThatCannotBeReadIsOpenedAgainOnlyOnRequest() throws {
    try FixtureGit(directory: repo.dir).makeUnreadable()
    let pullRequest = watch()
    settled(pullRequest)
    let failed = pullRequest.answer
    guard case .unavailable(.repositoryFailed(.reason(let reason))) = failed else {
      return XCTFail("git の失敗にならない: \(failed)")
    }
    XCTAssertTrue(reason.hasPrefix("fatal: invalid gitfile format: "), reason)

    try FileManager.default.removeItem(at: repo.dir.appendingPathComponent(".git"))
    pullRequest.reload()
    XCTAssertEqual(pullRequest.answer, failed, "引き直しだけでは開き直さない")
    pullRequest.reopenRepositoryIfFailed()
    XCTAssertEqual(pullRequest.answer, .reading)
    settled(pullRequest)
    XCTAssertEqual(pullRequest.answer, .unavailable(.notGit))
  }

  func testAFailedLookUpKeepsThePullRequestAndHoldsTheReason() throws {
    let pullRequest = try watchAnOpenPullRequest()
    pumpMain(until: { pullRequest.state?.content != nil }, "前提: PR の中身が届く")
    let state = try XCTUnwrap(pullRequest.state)
    let opened = answers["feat"]
    let ref = GitHubBranchRef(repo: me, branch: "feat")

    let failures: [(GitHubBranchPullRequests.Branch, BranchPullRequest.Unavailable)] = [
      (.gitHub(ref, pullRequests: .failure(.rateLimited)), .failed(.rateLimited)),
      (.gitHub(ref, pullRequests: .failure(.reason(""))), .failed(.reason(""))),
      (.unavailable(.unverified), .unverified),
    ]
    for (answer, reason) in failures {
      answers["feat"] = answer
      pullRequest.reload()
      pumpMain(until: { pullRequest.lookupFailure == reason }, "\(reason) を理由に持つ")
      XCTAssertTrue(pullRequest.isReadingFailed)
      XCTAssertEqual(pullRequest.answer, .pullRequest(state), "\(reason): PR を保つ")
      XCTAssertTrue(state.isWatched, "\(reason): PR の状態を見続ける")
    }

    answers["feat"] = opened
    pullRequest.reload()
    pumpMain(until: { pullRequest.lookupFailure == nil }, "引けたら理由は消える")
    XCTAssertEqual(pullRequest.answer, .pullRequest(state))
  }

  func testAFailureArrivingAfterTheLastWatcherLeftHoldsNoReason() throws {
    let pullRequest = try watchAnOpenPullRequest()
    pumpMain(until: { pullRequest.state?.content != nil }, "前提: PR の中身が届く")
    answers["feat"] = .gitHub(
      GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .failure(.rateLimited))
    holdsLookups = true
    pullRequest.reload()
    pumpMain(until: { self.held.count == 1 }, "前提: 引き直しの問い合わせの最中")
    pullRequest.endWatching()
    holdsLookups = false
    releaseLookups()
    XCTAssertNil(pullRequest.lookupFailure)
  }

  func testAFailureArrivingWhileWatchedHoldsTheReasonAtOnce() throws {
    let pullRequest = try watchAnOpenPullRequest()
    pumpMain(until: { pullRequest.state?.content != nil }, "前提: PR の中身が届く")
    answers["feat"] = .gitHub(
      GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .failure(.rateLimited))
    holdsLookups = true
    pullRequest.reload()
    pumpMain(until: { self.held.count == 1 }, "前提: 引き直しの問い合わせの最中")
    holdsLookups = false
    releaseLookups()
    XCTAssertEqual(
      pullRequest.lookupFailure, .failed(.rateLimited),
      "失敗を返した直後に理由を持つ。これが待たずに成り立たなくなったら、"
        + "testAFailureArrivingAfterTheLastWatcherLeftHoldsNoReason の確かめる時点も成り立たない")
  }

  func testAnAnswerThatRulesThePullRequestOutReplacesIt() throws {
    let replacements: [(GitHubBranchPullRequests.Branch, (BranchPullRequest.Answer) -> Bool)] = [
      (.unavailable(.ghMissing), { $0 == .unavailable(.ghMissing) }),
      (.unavailable(.ghUnauthed), { $0 == .unavailable(.ghUnauthed) }),
      (.unavailable(.notGitHub), { $0 == .unavailable(.notGitHub) }),
      (
        .gitHub(GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .success([])),
        { if case .noPullRequest = $0 { true } else { false } }
      ),
    ]
    let pullRequest = try watchAnOpenPullRequest()
    let opened = answers["feat"]
    for (answer, replaced) in replacements {
      answers["feat"] = opened
      pullRequest.reload()
      pumpMain(until: { pullRequest.state?.content != nil }, "前提: PR が出る")
      let state = try XCTUnwrap(pullRequest.state)

      answers["feat"] = answer
      pullRequest.reload()
      pumpMain(until: { replaced(pullRequest.answer) }, "\(answer) で答えを替える")
      XCTAssertNil(pullRequest.lookupFailure)
      XCTAssertFalse(state.isWatched, "前の PR を見るのをやめる")
    }
  }
}
