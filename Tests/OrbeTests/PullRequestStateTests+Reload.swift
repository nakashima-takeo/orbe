import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestStateTests {
  func testOnlyAMoveOfThePullRequestsTrackingRefsReadsAgain() throws {
    let tracked = try trackedState()

    tracked.move("refs/remotes/origin/feat", to: tracked.main)
    pumpMain(until: { self.gitHub.contentRequests.count == 1 }, "先頭のブランチの追跡 ref で読み直す")
    gitHub.answerContent()

    tracked.move("refs/remotes/origin/other", to: tracked.main)
    XCTAssertTrue(
      holds(for: 1) { self.gitHub.contentRequests.isEmpty }, "無関係なブランチの追跡 ref では読み直さない")

    tracked.move("refs/remotes/origin/main", to: tracked.head)
    pumpMain(until: { self.gitHub.contentRequests.count == 1 }, "ベースブランチの追跡 ref で読み直す")
  }

  func testANetworkOperationReadsAgainAndNothingIsReadAfterTheWatchersLeave() throws {
    let tracked = try trackedState()

    SourceControl.shared(for: tracked.repo.root).fetch()
    pumpMain(
      until: { self.gitHub.contentRequests.count == 1 }, timeout: 20, "フェッチの後に読み直す")
    gitHub.answerContent()

    tracked.state.endWatching()
    tracked.move("refs/remotes/origin/feat", to: tracked.main)
    XCTAssertTrue(holds(for: 1) { self.gitHub.contentRequests.isEmpty }, "見ている者がいなければ読まない")
  }

  func testLeavingWhileTheTrackingRefsAreReadAsksGitHubNothing() throws {
    let tracked = try trackedState()

    tracked.state.reload()
    tracked.state.endWatching()
    pumpMain(until: { self.readEndedOrAsked(tracked.state) }, "追跡 ref の値を読み終える")
    XCTAssertTrue(gitHub.contentRequests.isEmpty, "見ている者がいなければ問い合わせない")

    tracked.state.beginWatching()
    pumpMain(until: { self.readEndedOrAsked(tracked.state) }, "追跡 ref の値を読み終える")
    XCTAssertEqual(gitHub.contentRequests.count, 1, "戻ったら読み直す")
  }

  func testResolvingRootFilesReloadsOnlyWhenATrackingRefMovedBeforeWatchingStarted() throws {
    let tracked = try trackedState()
    let files = RootFiles.shared(for: tracked.repo.root)
    files.removeObserver(tracked.state)

    tracked.state.rootFilesDidResolve(files)
    XCTAssertTrue(
      holds(for: 1) { self.gitHub.contentRequests.isEmpty },
      "解決完了までに追跡 ref が動いていなければ問い合わせない")

    tracked.move("refs/remotes/origin/feat", to: tracked.main)
    XCTAssertTrue(gitHub.contentRequests.isEmpty, "前提: 監視経路外の移動だけではまだ読み直さない")

    tracked.state.rootFilesDidResolve(files)
    pumpMain(
      until: { self.gitHub.contentRequests.count == 1 },
      "解決完了時の照合で監視開始前の追跡 ref 移動を検知して読み直す")
    gitHub.answerContent()
  }

  private func trackedState() throws -> TrackedState {
    let repo = try TempGitRepo()
    repo.addOrigin()
    let main = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-q", "--allow-empty", "-m", "pr"]).isSuccess)
    let head = repo.head()
    XCTAssertTrue(repo.git(["push", "-q", "-u", "origin", "feat"]).isSuccess)
    let recorder = RemoteRefsRecorder()
    let files = RootFiles.shared(for: repo.root)
    files.addObserver(recorder)
    addTeardownBlock { @MainActor in files.removeObserver(recorder) }

    gitHub.content = .success(content(base: main, head: head))
    let state = PullRequestState.shared(for: key, source: gitHub.source)
    state.attach(repo: try repo.open(), fetchRemote: "origin", headRemote: "origin")
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    pumpMain(
      until: { state.content != nil && files.status != nil },
      "前提: 中身が読め、根のサービスの監視と初回取得が終わる")
    gitHub.answersAtOnce = false
    pumpMain(
      until: { !state.trackedRefs.contains(where: state.tracking.lacks) },
      "前提: 中身から分かった追跡 ref の値を覚える")
    return TrackedState(repo: repo, state: state, main: main, head: head, recorder: recorder)
  }

  private func readEndedOrAsked(_ state: PullRequestState) -> Bool {
    !state.isReading || !gitHub.contentRequests.isEmpty
  }
}

@MainActor
private struct TrackedState {
  let repo: TempGitRepo
  let state: PullRequestState
  let main: String
  let head: String
  let recorder: RemoteRefsRecorder

  func move(_ ref: String, to commit: String) {
    let before = recorder.moves
    XCTAssertTrue(repo.git(["update-ref", ref, commit]).isSuccess)
    pumpMain(until: { recorder.moves > before }, "前提: リモート追跡の ref が動いたと知らせる")
  }
}
