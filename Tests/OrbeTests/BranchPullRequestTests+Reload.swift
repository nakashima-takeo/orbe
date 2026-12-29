import OrbeTestSupport
import XCTest

@testable import Orbe

extension BranchPullRequestTests {
  func testANetworkOperationInOrbeLooksUpAgain() throws {
    repo.addOrigin()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    answers["feat"] = .unavailable(.notGitHub)
    let pullRequest = watch()
    pumpMain(until: { pullRequest.answer == .unavailable(.notGitHub) })
    SourceControl.shared(for: repo.root).fetch()
    pumpMain(until: { self.lookups.count == 2 }, timeout: 20, "フェッチの後に問い直す")
  }

  func testOnlyAMoveOfTheBranchsTrackingRefLooksUpAgain() throws {
    let refs = try trackedBranch()
    let pullRequest = watch()
    pumpMain(until: { pullRequest.answer == .unavailable(.notGitHub) })

    try moveRemoteRef("refs/remotes/origin/other", to: refs.main, watchedBy: refs.recorder)
    XCTAssertTrue(
      holds(for: 1) { self.lookups == ["feat"] }, "無関係なブランチの追跡 ref では問い直さない")

    try moveRemoteRef("refs/remotes/origin/feat", to: refs.main, watchedBy: refs.recorder)
    pumpMain(until: { self.lookups.count == 2 }, "push 先の追跡 ref が動いたら問い直す")
  }

  func testSwitchingTheBranchWhileReadingDropsTheOldAnswerAtOnce() throws {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    answers["feat"] = .unavailable(.notGitHub)
    answers["other"] = .unavailable(.unverified)
    let pullRequest = watch()
    pumpMain(until: { pullRequest.answer == .unavailable(.notGitHub) })
    holdsLookups = true
    pullRequest.reload()
    pumpMain(until: { self.held.count == 1 }, "前提: 問い合わせの最中")

    XCTAssertTrue(repo.git(["switch", "-q", "-c", "other"]).isSuccess)
    let files = RootFiles.shared(for: repo.root)
    pumpMain(until: { files.status?.branch?.name == "other" }, "前提: 切り替えを知る")
    XCTAssertEqual(pullRequest.answer, .reading)

    holdsLookups = false
    releaseLookups()
    pumpMain(until: { pullRequest.answer == .unavailable(.unverified) }, "新しいブランチの答え")
  }

  func testATrackingRefMoveWhileReadingLooksUpAgainAfterwards() throws {
    let refs = try trackedBranch()
    holdsLookups = true
    _ = watch()
    pumpMain(until: { self.held.count == 1 }, "前提: 最初の問い合わせの最中")

    try moveRemoteRef("refs/remotes/origin/feat", to: refs.main, watchedBy: refs.recorder)
    XCTAssertTrue(holds(for: 1) { self.lookups.count == 1 }, "前提: 問い合わせの最中は問い直さない")
    holdsLookups = false
    releaseLookups()
    pumpMain(until: { self.lookups.count == 2 }, "終わった後に問い直す")
    XCTAssertTrue(holds(for: 1) { self.lookups.count == 2 }, "1 回だけ")
  }

  func testComingBackToTheSameBranchFromADetachedHeadLooksUpAgain() {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    answers["feat"] = .unavailable(.notGitHub)
    let pullRequest = watch()
    pumpMain(until: { pullRequest.answer == .unavailable(.notGitHub) })
    XCTAssertTrue(repo.git(["switch", "-q", "--detach"]).isSuccess)
    pumpMain(until: { pullRequest.answer == .unavailable(.detached) }, "ブランチに居ない")

    XCTAssertTrue(repo.git(["switch", "-q", "feat"]).isSuccess)
    pumpMain(until: { pullRequest.answer == .unavailable(.notGitHub) }, "戻ったブランチの答え")
    XCTAssertEqual(lookups, ["feat", "feat"])
  }

  func testAnotherWatcherDoesNotLookUpAgain() {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    answers["feat"] = .unavailable(.notGitHub)
    let pullRequest = watch()
    pumpMain(until: { pullRequest.answer == .unavailable(.notGitHub) })

    pullRequest.beginWatching()
    addTeardownBlock { @MainActor in pullRequest.endWatching() }
    XCTAssertTrue(holds(for: 1) { self.lookups == ["feat"] })
  }

  func testAnAnswerArrivingAfterTheLastWatcherLeftDoesNotWatchThePullRequest() throws {
    holdsLookups = true
    let pullRequest = try watchAnOpenPullRequest()
    pumpMain(until: { self.held.count == 1 }, "前提: 問い合わせの最中")
    let key = PullRequestState.Key(
      commonDir: try repo.open().commonDir,
      id: try XCTUnwrap(GitHubItemID(repo: "me/r", number: 9)))
    pullRequest.endWatching()
    holdsLookups = false
    releaseLookups()

    let state = PullRequestState.shared(for: key, source: source)
    XCTAssertFalse(state.isWatched)
    XCTAssertNil(pullRequest.state, "答えは出さない")
  }

  func testAnAnswerArrivingWhileWatchedWatchesThePullRequestAtOnce() throws {
    holdsLookups = true
    let pullRequest = try watchAnOpenPullRequest()
    pumpMain(until: { self.held.count == 1 }, "前提: 問い合わせの最中")
    let key = PullRequestState.Key(
      commonDir: try repo.open().commonDir,
      id: try XCTUnwrap(GitHubItemID(repo: "me/r", number: 9)))
    holdsLookups = false
    releaseLookups()

    let state = PullRequestState.shared(for: key, source: source)
    XCTAssertTrue(
      state.isWatched,
      "答えた直後に PR の状態を見始める。これが待たずに成り立たなくなったら、"
        + "testAnAnswerArrivingAfterTheLastWatcherLeftDoesNotWatchThePullRequest の確かめる時点も成り立たない")
    XCTAssertTrue(pullRequest.state === state, "答えを出す")
  }

  func testAMoveOfThePullRequestsBaseTrackingRefLooksUpAgain() throws {
    let refs = try trackedBranch()
    repositories = ["origin": .github(me)]
    content = pullRequestContent(base: refs.main)
    answers["feat"] = .gitHub(
      GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .success([pr(9, state: "OPEN")]))
    let pullRequest = watch()
    pumpMain(until: { pullRequest.drift == .inSync }, "前提: PR の中身が届く")
    pumpMain(
      until: { !pullRequest.tracking.lacks("refs/remotes/origin/main") },
      "前提: ベースブランチの追跡 ref の値を覚える")
    let looked = lookups.count

    try moveRemoteRef("refs/remotes/origin/other", to: refs.main, watchedBy: refs.recorder)
    XCTAssertTrue(
      holds(for: 1) { self.lookups.count == looked }, "無関係なブランチの追跡 ref では問い直さない")

    let advanced = repo.git(["commit-tree", "main^{tree}", "-p", "main", "-m", "base"]).stdoutText
      .trimmingCharacters(in: .newlines)
    try moveRemoteRef("refs/remotes/origin/main", to: advanced, watchedBy: refs.recorder)
    pumpMain(until: { self.lookups.count == looked + 1 }, "ベースブランチの追跡 ref が動いたら問い直す")
  }

  func testAPushRefMoveRightAfterThePullRequestIsGoneLooksUpAgain() throws {
    let refs = try trackedBranch()
    repositories = ["origin": .github(me)]
    content = pullRequestContent(base: refs.main)
    answers["feat"] = .gitHub(
      GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .success([pr(9, state: "OPEN")]))
    let pullRequest = watch()
    pumpMain(until: { pullRequest.drift == .inSync }, "前提: PR の中身が届く")
    pumpMain(
      until: { !pullRequest.tracking.lacks("refs/remotes/origin/main") },
      "前提: ベースブランチの追跡 ref の値を覚える")
    answers["feat"] = .gitHub(GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .success([]))
    pullRequest.reload()
    pumpMain(until: { pullRequest.state == nil && pullRequest.answer != .reading }, "前提: PR が無くなる")
    let looked = lookups.count

    try moveRemoteRef("refs/remotes/origin/feat", to: refs.main, watchedBy: refs.recorder)
    pumpMain(until: { self.lookups.count == looked + 1 }, "push 先の追跡 ref が動いたら問い直す")
  }

  func testATriggerReadsTheContentOnceAndThePullRequestDiffAloneKeepsFollowing() throws {
    let refs = try trackedBranch()
    repositories = ["origin": .github(me)]
    content = pullRequestContent(base: refs.main)
    answers["feat"] = .gitHub(
      GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .success([pr(9, state: "OPEN")]))
    let pullRequest = watch()
    pumpMain(until: { pullRequest.state?.content != nil }, "前提: PR の中身が届く")
    let state = try XCTUnwrap(pullRequest.state)
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    contentReads = 0
    let notified = refs.recorder.moves

    SourceControl.shared(for: repo.root).fetch()
    pumpMain(until: { self.lookups.count == 2 }, timeout: 20, "前提: フェッチの後に問い直す")
    pumpMain(until: { !state.isReading }, "中身の読みが終わる")
    pumpMain(until: { refs.recorder.moves > notified }, "前提: リモート追跡の ref が動いたと知らせる")
    XCTAssertTrue(holds(for: 1) { self.contentReads == 1 }, "中身の問い合わせは 1 回")

    pullRequest.endWatching()
    contentReads = 0
    try moveRemoteRef("refs/remotes/origin/feat", to: refs.main, watchedBy: refs.recorder)
    pumpMain(until: { self.contentReads == 1 }, "PR の diff だけで読み直す")
    XCTAssertEqual(lookups.count, 2, "ブランチの PR は問い直さない")
  }

  func testComingBackWithNobodyHoldingTheRootLooksUpAgain() {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    answers["feat"] = .unavailable(.notGitHub)
    let pullRequest = watch()
    pumpMain(until: { pullRequest.answer == .unavailable(.notGitHub) })
    weak let root = RootFiles.shared(for: repo.root)
    pullRequest.endWatching()
    pumpMain(until: { root == nil }, "前提: 根のサービスをほかに誰も持っていない")

    pullRequest.beginWatching()
    pumpMain(until: { self.lookups.count == 2 }, "戻ったら問い直す")
    XCTAssertTrue(holds(for: 1) { self.lookups.count == 2 }, "1 回だけ")
  }

  func testWatchingADetachedHeadForTheFirstTimeSaysSo() {
    XCTAssertTrue(repo.git(["switch", "-q", "--detach"]).isSuccess)
    let pullRequest = watch()
    pumpMain(until: { pullRequest.answer == .unavailable(.detached) }, "ブランチに居ない")
  }

  func testLeavingDuringAQueryAndComingBackWithNobodyHoldingTheRootAnswers() {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    answers["feat"] = .unavailable(.notGitHub)
    holdsLookups = true
    let pullRequest = watch()
    weak let root = RootFiles.shared(for: repo.root)
    pumpMain(until: { self.held.count == 1 }, "前提: 問い合わせの最中")
    pullRequest.endWatching()
    pumpMain(until: { root == nil }, "前提: 根のサービスをほかに誰も持っていない")
    holdsLookups = false
    releaseLookups()
    XCTAssertEqual(pullRequest.answer, .reading, "前提: 去った後に届いた答えは出さない")

    pullRequest.beginWatching()
    pumpMain(until: { pullRequest.answer == .unavailable(.notGitHub) }, "答えが出る")
  }

  func testLeavingBeforeTheQueryIsSentAsksGitHubNothing() {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    answers["feat"] = .unavailable(.notGitHub)
    let pullRequest = watch()
    pumpMain(until: { pullRequest.answer == .unavailable(.notGitHub) })
    let root = RootFiles.shared(for: repo.root)
    pullRequest.endWatching()

    pullRequest.beginWatching()
    pullRequest.endWatching()
    XCTAssertTrue(holds(for: 1) { self.lookups == ["feat"] })
    XCTAssertTrue(root.isResolved, "前提: 根のサービスは判定済みのまま（問い合わせに進める状態）")
    pullRequest.beginWatching()
    pumpMain(until: { self.lookups.count == 2 }, "戻ったら問い直す")
  }

  func testLeavingBeforeTheAnswerSkipsThePublishedCheck() {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    answers["feat"] = .gitHub(GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .success([]))
    holdsLookups = true
    let pullRequest = watch()
    pumpMain(until: { self.held.count == 1 }, "前提: 問い合わせの最中")
    pullRequest.endWatching()
    releaseLookups()
    XCTAssertEqual(publishedChecks, [])
  }

  func testAnAnswerWhileWatchedAsksWhetherTheBranchIsPublishedAtOnce() {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    answers["feat"] = .gitHub(GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .success([]))
    holdsLookups = true
    _ = watch()
    pumpMain(until: { self.held.count == 1 }, "前提: 問い合わせの最中")
    releaseLookups()
    XCTAssertEqual(
      publishedChecks, [GitHubBranchRef(repo: me, branch: "feat")],
      "答えた直後に在るかを問い合わせる。これが待たずに成り立たなくなったら、"
        + "testLeavingBeforeTheAnswerSkipsThePublishedCheck の確かめる時点も成り立たない")
  }

  func testAReloadWithoutAPullRequestChecksThePublishedStateAgainKeepingTheAnswer() {
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    answers["feat"] = .gitHub(GitHubBranchRef(repo: me, branch: "feat"), pullRequests: .success([]))
    holdsPublishedChecks = true
    let pullRequest = watch()
    pumpMain(until: { self.heldChecks.count == 1 }, "前提: 在るかを確かめている")
    heldChecks[0](.success(false))
    XCTAssertEqual(published(pullRequest), .no, "前提: 未公開と分かる")

    pullRequest.reload()
    pumpMain(until: { self.heldChecks.count == 2 }, "読み直しで在るかを問い合わせ直す")
    XCTAssertEqual(published(pullRequest), .no, "問い合わせ直している間は前の値のまま")
    pullRequest.reload()
    pumpMain(until: { self.lookups.count == 3 }, "前提: 問い合わせの最中にもう一度読み直した")

    heldChecks[1](.success(true))
    XCTAssertEqual(published(pullRequest), .no, "読み直す前に実行中だった問い合わせの結果は反映しない")
    pumpMain(until: { self.heldChecks.count == 3 }, "問い合わせ直す")
    heldChecks[2](.success(true))
    XCTAssertEqual(published(pullRequest), .yes)
  }

  private func published(_ pullRequest: BranchPullRequest) -> BranchPullRequest.Published? {
    guard case .noPullRequest(let creation) = pullRequest.answer else { return nil }
    return creation.published
  }

  func releaseLookups() {
    let answers = held
    held = []
    for answer in answers { answer() }
  }

  private func trackedBranch() throws -> (main: String, recorder: RemoteRefsRecorder) {
    repo.addOrigin()
    let main = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try repo.write("b.txt", "b\n")
    XCTAssertTrue(repo.git(["add", "-A"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "b"]).isSuccess)
    XCTAssertTrue(repo.git(["push", "-q", "-u", "origin", "feat"]).isSuccess)
    answers["feat"] = .unavailable(.notGitHub)
    let recorder = RemoteRefsRecorder()
    let files = RootFiles.shared(for: repo.root)
    files.addObserver(recorder)
    addTeardownBlock { @MainActor in files.removeObserver(recorder) }
    return (main, recorder)
  }

  private func moveRemoteRef(
    _ ref: String, to commit: String, watchedBy recorder: RemoteRefsRecorder
  )
    throws
  {
    let before = recorder.moves
    XCTAssertTrue(repo.git(["update-ref", ref, commit]).isSuccess)
    pumpMain(until: { recorder.moves > before }, "前提: リモート追跡の ref が動いたと知らせる")
  }
}

@MainActor
final class RemoteRefsRecorder: RootFilesObserver {
  var moves = 0
  func rootFiles(_ files: RootFiles, filesDidChange change: RootFiles.Change) {}
  func rootFilesStatusDidChange(_ files: RootFiles) {}
  func rootFiles(_ files: RootFiles, versionDidChange version: RootFiles.Version) {}
  func rootFilesGitStateDidChange(_ files: RootFiles, remoteRefsChanged: Bool) {
    if remoteRefsChanged { moves += 1 }
  }
}
