import OrbeTestSupport
import XCTest

@testable import Orbe

extension PullRequestStateTests {
  private func review(head: String = "h", threads: [String] = []) -> GitHubPullRequestReview {
    GitHubPullRequestReview(
      viewerIsAuthor: false, headCommit: head, pendingReview: nil,
      threads: threads.map {
        .init(
          id: $0, path: "a", lines: .at(.new, 1), isResolved: false, canReply: true,
          canResolve: true, canUnresolve: false, comments: [])
      })
  }

  private func readState() -> PullRequestState {
    let state = PullRequestState.shared(for: key, source: gitHub.source)
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    gitHub.content = .success(content())
    gitHub.review = .success(review())
    state.reload()
    return state
  }

  func testTheReviewIsReadWithTheContentAndOnlyWhileWatched() {
    let state = PullRequestState.shared(for: key, source: gitHub.source)
    gitHub.content = .success(content())
    state.reload()
    XCTAssertEqual(gitHub.reviewReads, 0, "見ている者がいなければ読まない")

    gitHub.answersReviewAtOnce = false
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    state.reload()
    state.reload()
    XCTAssertEqual(gitHub.reviewReads, 1)
    gitHub.answerReview()
    XCTAssertEqual(gitHub.reviewReads, 2, "終わった後の 1 回")
    gitHub.answerReview()
    XCTAssertEqual(gitHub.reviewReads, 2, "それより多くは読まない")
    XCTAssertEqual(state.review, review())
  }

  func testThreadsReadAtAnotherHeadAreNotPlaced() {
    let state = readState()
    gitHub.review = .success(review(head: "h", threads: ["T1"]))
    state.reload()
    XCTAssertEqual(state.threads(at: "h")?.map(\.id), ["T1"])
    XCTAssertNil(state.threads(at: "h2"), "diff が見せている先頭と違う間は、スレッドはまだ無い")
  }

  private var reads: Int { gitHub.contentReads + gitHub.reviewReads }

  func testHeadsReadAcrossAPushAreAlignedByRereadingBoth() {
    let state = readState()
    gitHub.answersAtOnce = false
    gitHub.answersReviewAtOnce = false
    let before = reads
    state.reload()
    gitHub.content = .success(content(head: "h1"))
    gitHub.answerContent()
    gitHub.answerReview()
    gitHub.review = nil

    gitHub.answerReview()
    gitHub.answerContent()

    XCTAssertEqual(reads, before + 4)
    XCTAssertNotNil(state.threads(at: "h1"))
    XCTAssertTrue(
      state.writeReview(.addThread(path: "a", lines: .at(.new, 1), commit: "h1", body: "x")) { _ in
      })
  }

  func testAReviewReadAheadOfTheContentAfterAWriteIsAligned() {
    let state = readState()
    XCTAssertTrue(state.writeReview(.setResolved(thread: "T1", true)) { _ in })
    gitHub.review = .success(review(head: "h2", threads: ["T1"]))
    gitHub.content = .success(content(head: "h2"))
    let before = reads

    gitHub.finishReviewWrite()

    XCTAssertEqual(reads, before + 3)
    XCTAssertEqual(state.threads(at: "h2")?.map(\.id), ["T1"])
  }

  func testAMismatchThatSurvivesTheRereadWaitsForTheNextTrigger() {
    let state = readState()
    gitHub.review = .success(review(head: "h2"))
    XCTAssertTrue(state.writeReview(.setResolved(thread: "T1", true)) { _ in })
    let before = reads
    gitHub.finishReviewWrite()
    XCTAssertEqual(reads, before + 3, "揃える 2 本の後は読まない")
    XCTAssertEqual(state.content?.headCommit, "h", "前提: 中身の答えが遅れている")

    gitHub.content = .success(content(head: "h2"))
    state.reload()
    XCTAssertEqual(state.content?.headCommit, "h2")
  }

  func testAFailedAligningReadStopsWithTheFailureUntilTheNextTrigger() {
    let state = readState()
    gitHub.answersReviewAtOnce = false
    XCTAssertTrue(state.writeReview(.setResolved(thread: "T1", true)) { _ in })
    let before = reads
    gitHub.finishReviewWrite()
    gitHub.review = .success(review(head: "h2"))
    gitHub.content = .failure(.unreachable)
    gitHub.answerReview()
    gitHub.review = .success(review(head: "h3"))
    gitHub.answerReview()
    XCTAssertEqual(reads, before + 3, "揃える 2 本の後は読まない")
    XCTAssertEqual(state.contentFailure, .unreachable)

    gitHub.content = .success(content(head: "h3"))
    state.reload()
    gitHub.answerReview()
    XCTAssertEqual(state.content?.headCommit, "h3")
    XCTAssertEqual(state.review?.headCommit, "h3")
    XCTAssertNil(state.contentFailure)
  }

  func testHeadsThatAgreeAfterAPushNeedNoMoreReads() {
    let state = readState()
    gitHub.content = .success(content(head: "h1"))
    gitHub.review = nil
    let before = reads

    state.reload()

    XCTAssertEqual(reads, before + 2)
    XCTAssertNotNil(state.threads(at: "h1"))
  }

  func testWritesAreRefusedUntilTheReviewIsRead() {
    let state = PullRequestState.shared(for: key, source: gitHub.source)
    gitHub.content = .success(content())
    gitHub.review = .failure(.unreachable)
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    XCTAssertNotNil(state.content)
    XCTAssertFalse(
      state.writeReview(
        GitHubReply(thread: "T1", body: "x", delivery: .toPendingReview, resolve: false)
      ) { _ in })
    XCTAssertTrue(gitHub.reviewWrites.isEmpty)
  }

  func testANewThreadOnAnotherHeadIsRefused() {
    let state = readState()
    XCTAssertFalse(
      state.writeReview(.addThread(path: "a", lines: .at(.new, 1), commit: "h2", body: "x")) { _ in
      })
    XCTAssertTrue(gitHub.reviewWrites.isEmpty)
    XCTAssertTrue(
      state.writeReview(.addThread(path: "a", lines: .at(.new, 1), commit: "h", body: "x")) { _ in }
    )
  }

  private func submittableState() throws -> (TempGitRepo, PullRequestState) {
    let repo = try TempGitRepo()
    let base = repo.head()
    XCTAssertTrue(repo.git(["commit", "-q", "--allow-empty", "-m", "pr"]).isSuccess)
    let state = PullRequestState.shared(for: key, source: gitHub.source)
    state.attach(repo: try repo.open(), fetchRemote: nil, headRemote: nil)
    gitHub.content = .success(content(base: base, head: repo.head()))
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    pumpMain(until: { state.isReviewAligned }, "前提: diff の両端・中身・レビューのやりとりの先頭が揃う")
    return (repo, state)
  }

  private func push(_ repo: TempGitRepo, _ state: PullRequestState) throws {
    XCTAssertTrue(repo.git(["commit", "-q", "--allow-empty", "-m", "push"]).isSuccess)
    let previous = try XCTUnwrap(gitHub.content.get())
    gitHub.content = .success(content(base: previous.baseCommit, head: repo.head()))
    state.reload()
  }

  func testASubmissionIsSentOnceAndBoundToTheSeenHead() throws {
    let (repo, state) = try submittableState()
    XCTAssertTrue(state.writeReview(.submit(.approve, body: "")) { _ in })
    XCTAssertFalse(state.writeReview(.submit(.approve, body: "")) { _ in }, "走っている間の 2 回目")
    XCTAssertEqual(gitHub.reviewWrites.map(\.request), [.write(.submit(.approve, body: ""))])
    XCTAssertEqual(gitHub.reviewWrites.first?.reviewedCommit, repo.head())

    gitHub.finishReviewWrite()
    pumpMain(until: { !state.isWritingReview(.submission) }, "送信が終わる")
    XCTAssertTrue(state.writeReview(.submit(.comment, body: "次")) { _ in }, "終われば次を受け付ける")
  }

  func testASubmissionIsRefusedWhileTheReviewIsOfAnotherHead() throws {
    let (repo, state) = try submittableState()
    let seen = repo.head()
    gitHub.review = .success(review(head: seen))
    try push(repo, state)
    pumpMain(
      until: {
        state.content?.headCommit == repo.head() && !state.isReading && !state.isReadingReview
      },
      "中身だけが新しい先頭になる")

    XCTAssertFalse(state.writeReview(.submit(.approve, body: "")) { _ in })
    XCTAssertTrue(gitHub.reviewWrites.isEmpty)
  }

  func testAQueuedSubmissionKeepsTheHeadSeenWhenItWasAccepted() throws {
    let (repo, state) = try submittableState()
    let seen = repo.head()
    XCTAssertTrue(
      state.writeReview(
        GitHubReply(thread: "T", body: "x", delivery: .toPendingReview, resolve: false)
      ) { _ in })
    XCTAssertTrue(state.writeReview(.submit(.approve, body: "")) { _ in })
    try push(repo, state)
    pumpMain(until: { state.isReviewAligned && state.review?.headCommit == repo.head() }, "先頭が進む")

    gitHub.finishReviewWrite()
    pumpMain(until: { gitHub.reviewWrites.count == 1 }, "積んだ送信を送る")
    XCTAssertEqual(gitHub.reviewWrites.first?.request, .write(.submit(.approve, body: "")))
    XCTAssertEqual(gitHub.reviewWrites.first?.reviewedCommit, seen)
  }

  func testASubmittedReviewReadsTheResultsAgain() throws {
    let (_, state) = try submittableState()
    gitHub.results = .success(
      GitHubPullRequestResults(
        headCommit: "h", decision: .approved, opinions: [.init(author: "me", verdict: .approved)],
        unreadOpinions: 0, checkCounts: .init(), checks: [], unreadChecks: 0))
    state.reviewDraft.event = .approve
    XCTAssertTrue(state.submitReview { _ in })

    gitHub.finishReviewWrite()
    pumpMain(until: { state.results?.decision == .approved }, "送信が通ると、結果を読み直す")
  }
}
