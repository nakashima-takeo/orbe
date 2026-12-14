import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR 概要の一覧の保留中 reveal と PR 非 open 化、および版不一致中のスレッド消失＋`stoppedAligning` 破棄。
extension EditorDiffListPullRequestTests {
  /// `alignHeads` 中に一覧外パスを `pendingReveal` に保留した状態で、PR が非 open（`.closed`）化と同時にそのパスが変更ファイルに
  /// 入っても誤って `reveal`・畳み展開・`revealing` 残留が起きない。
  func testClosingPullRequestDiscardsPendingRevealWhenPathArrivesSimultaneously() throws {
    let env = try makeTwoPullRequestHost()
    defer { env.cleanup() }
    let (held, state) = try openPullRequestOverview(in: env)

    try Data("let added = 1\n".utf8).write(to: env.repo.dir.appendingPathComponent("added.swift"))
    XCTAssertTrue(env.repo.git(["add", "added.swift"]).isSuccess)
    XCTAssertTrue(env.repo.git(["commit", "-qm", "add added.swift"]).isSuccess)
    let head2 = env.repo.head()
    try startMismatchedAlignment(
      in: env, state: state, head2: head2,
      threads: [makeSampleThread(id: "T_added", path: "added.swift", comment: "C_added")])

    let unresolved = try XCTUnwrap(
      state.placements.unresolvedThreads.first { $0.thread == "T_added" })
    env.pane.pullRequest.showThread(unresolved)
    XCTAssertEqual(held.pendingReveal?.key.path, "added.swift", "前提: 保留 reveal が積まれる")

    env.gitHub1.content = .success(
      env.makeContentAt(
        1, ["first.swift", "added.swift"], head2, .closed, viewed: ["added.swift"]))
    env.gitHub1.answerReview()
    env.gitHub1.answerContent()
    pumpMain(
      until: {
        !state.isOpenPullRequest && held.files.contains { $0.path == "added.swift" }
      }, "前提: PR が .closed になり added.swift が一覧へ入る")
    let addedKey = try XCTUnwrap(held.files.first { $0.path == "added.swift" })
    XCTAssertNil(held.pendingReveal, "非 open 化で保留 reveal が破棄される")
    XCTAssertNil(held.revealing, "非 open 化で誤発火せず revealing も残留しない")
    XCTAssertTrue(held.isCollapsed(addedKey), "確認済みの added.swift が誤って展開されない")
    XCTAssertNil(held.diff(of: addedKey), "畳まれた区画の diff が誤って用意されない")
  }

  /// `alignHeads` 中に一覧外パスを `pendingReveal` に保留した状態で、そのパスが未到着・版不一致のまま PR が非 open（`.closed`）化
  /// しても保留 reveal が即破棄される。
  func testClosingPullRequestDiscardsPendingRevealWhenPathHasNotArrived() throws {
    let env = try makeTwoPullRequestHost()
    defer { env.cleanup() }
    let (held, state) = try openPullRequestOverview(in: env)

    let head2 = String(repeating: "2", count: 40)
    try startMismatchedAlignment(
      in: env, state: state, head2: head2,
      threads: [makeSampleThread(id: "T_missing", path: "missing.swift", comment: "C_missing")])

    let unresolved = try XCTUnwrap(
      state.placements.unresolvedThreads.first { $0.thread == "T_missing" })
    env.pane.pullRequest.showThread(unresolved)
    XCTAssertEqual(held.pendingReveal?.key.path, "missing.swift", "前提: 保留 reveal が積まれる")

    env.gitHub1.content = .success(env.makeContentAt(1, ["first.swift"], env.head, .closed))
    env.gitHub1.answerReview()
    env.gitHub1.answerContent()
    pumpMain(until: { !state.isOpenPullRequest }, "前提: PR が未到着のまま .closed になる")
    XCTAssertNil(held.pendingReveal, "未到着・版不一致でも非 open 化で保留 reveal が破棄される")
    XCTAssertNil(held.revealing)
  }

  /// 旧版 diff を表示中で版不一致の間に reveal 待機しているスレッドが `review.threads` から消えつつ `alignHeads` が停止したとき、
  /// `revealRequest` と `EditorDiffList.revealing` が残留せず破棄される。
  func testDisappearedThreadDiscardsRevealRequestWhenAlignmentStopsAtMismatchedHead() throws {
    let env = try makeTwoPullRequestHost()
    defer { env.cleanup() }
    let (held, state) = try openPullRequestOverview(in: env)
    let firstKey = try XCTUnwrap(held.files.first { $0.path == "first.swift" })
    pumpMain(
      until: { held.diff(of: firstKey)?.content == .ready }, "前提: 旧版 H1 で first.swift が表示済み")

    let head2 = String(repeating: "4", count: 40)
    try startMismatchedAlignment(
      in: env, state: state, head2: head2,
      threads: [makeSampleThread(id: "T_vanish", path: "first.swift", comment: "C_vanish")])

    held.reveal(
      .thread("T_vanish", comment: "C_vanish", highlight: true), in: firstKey,
      motion: .editorSmooth)
    XCTAssertEqual(held.revealing, firstKey, "前提: first.swift への reveal が待機中")
    XCTAssertEqual(
      held.diff(of: firstKey)?.comments?.revealRequest?.thread, "T_vanish",
      "前提: revealRequest が待機中")

    env.gitHub1.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: head2, pendingReview: nil, threads: []))
    env.gitHub1.answerReview()
    env.gitHub1.answerContent()
    pumpMain(
      until: { state.stoppedAligning && state.review?.threads.isEmpty == true },
      "前提: スレッド消失かつ head 不一致のまま alignHeads が停止する")
    XCTAssertNotEqual(state.review?.headCommit, state.diffEnds?.head, "前提: head は依然不一致")
    XCTAssertNil(
      held.diff(of: firstKey)?.comments?.revealRequest,
      "スレッド消失＋stoppedAligning で revealRequest が残留しない")
    XCTAssertNil(held.revealing, "EditorDiffList.revealing も残留しない")
  }

  func openPullRequestOverview(in env: TwoPullRequestHost) throws -> (
    EditorDiffList, PullRequestState
  ) {
    env.tab.group.editor.selectScreen(.pullRequest)
    env.pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { env.pane.pullRequest.state?.content?.number == 1 && env.pane.diffList != nil },
      "前提: PR #1 の概要一覧が出る")
    let held = try XCTUnwrap(env.pane.diffList)
    let state = try XCTUnwrap(env.pane.pullRequest.state)
    pumpMain(until: { state.diffEnds?.head == env.head }, "前提: 旧版 H1 の両端が揃う")
    return (held, state)
  }

  func makeSampleThread(
    id: String, path: String, comment: String
  ) -> GitHubPullRequestReview.Thread {
    GitHubPullRequestReview.Thread(
      id: id, path: path, lines: .at(.new, 1), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [
        .init(
          id: comment, author: "sora", body: "スレッドのコメント",
          createdAt: Date(timeIntervalSince1970: 0), isPending: false)
      ])
  }

  func startMismatchedAlignment(
    in env: TwoPullRequestHost, state: PullRequestState, head2: String,
    threads: [GitHubPullRequestReview.Thread]
  ) throws {
    env.gitHub1.answersAtOnce = false
    env.gitHub1.answersReviewAtOnce = false
    env.gitHub1.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: head2, pendingReview: nil, threads: threads))
    state.reload()
    pumpMain(
      until: { !env.gitHub1.contentRequests.isEmpty && !env.gitHub1.reviewRequests.isEmpty },
      "前提: 再読込が始まる")
    env.gitHub1.answerReview()
    env.gitHub1.answerContent()
    pumpMain(
      until: {
        state.review?.headCommit == head2 && state.content?.headCommit == env.head
          && !state.stoppedAligning && !env.gitHub1.contentRequests.isEmpty
          && !env.gitHub1.reviewRequests.isEmpty
      }, "前提: head 不一致で alignHeads 進行中")
  }
}
