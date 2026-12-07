import OrbeTestSupport
import XCTest

@testable import Orbe

/// 未送信のコメントの一覧（`pendingComments`）——最後に読めたレビューのやりとりの未送信のコメントだけを、パスの順 → 行の順
/// （行を持たないものはそのファイルの最後）→ 書いた時刻の順に並べ、今の diff に置けないものを置けないと示す。概要の未解決の
/// スレッドの一覧（`unresolvedThreads`）も同じ並びで、解決済みのスレッドは数だけを持つ。
///
/// 壊れると何が起きるか: レビューのポップアップの「未送信のコメント」に送信済みのコメントが混ざる・レビューに追加したコメントが出ない・
/// 並びがファイルと行の順にならない。行を持たないスレッドのコメントの行を押すと、diff に無い場所へ移ろうとする。読み直して
/// 送信済みになったコメントが一覧に残る。概要の未解決のスレッドに解決済みのスレッドが混ざる・返信の本文が出る・本文の 2 行目以降が
/// 行に出る。
extension PullRequestStateTests {
  /// 未送信のコメントだけを、パス → 行（行を持たないものはそのファイルの最後）→ 書いた時刻の順に並べ、行を持たないスレッドの
  /// コメントを置けないと示す。読み直せば、その答えの一覧になる。
  func testPendingCommentsAreListedByPathLineAndTimeFromTheLastRead() {
    let state = PullRequestState.shared(for: key, source: gitHub.source)
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    let early = Date(timeIntervalSince1970: 100)
    let late = Date(timeIntervalSince1970: 200)
    let threads = [
      thread("T_b", path: "b", line: 1, [comment("b-1", at: early)]),
      thread("T_a_file", path: "a", line: nil, [comment("a-file", at: early)]),
      thread(
        "T_a5_late", path: "a", line: 5,
        [comment("a5-sent", at: early, pending: false), comment("a5-late", at: late)]),
      thread("T_a2", path: "a", line: 2, [comment("a2", at: late)]),
      thread("T_a5_early", path: "a", line: 5, [comment("a5-early", at: early)]),
    ]
    gitHub.content = .success(content())
    gitHub.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: "h", pendingReview: .init(id: "R", commentCount: 5),
        threads: threads))
    state.reload()

    XCTAssertEqual(
      state.pendingComments.map(\.id), ["a2", "a5-early", "a5-late", "a-file", "b-1"],
      "送信済みのコメントを除き、パス → 行 → 時刻の順。行を持たないものはそのファイルの最後")
    XCTAssertEqual(state.pendingComments.filter { !$0.isPlaceable }.map(\.id), ["a-file"])

    gitHub.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: "h", pendingReview: .init(id: "R", commentCount: 1),
        threads: [threads[0]]))
    state.reload()
    XCTAssertEqual(state.pendingComments.map(\.id), ["b-1"], "読み直した答えの一覧になる")
  }

  /// 概要の未解決のスレッドの一覧は、解決済みを除いたスレッドを未送信のコメントと同じ並びで挙げ、最初のコメントと、その本文の
  /// 先頭の 1 行を出す。解決済みのスレッドは数だけを持つ。行を持たないスレッドは置けないと示す。
  func testUnresolvedThreadsShowTheirFirstCommentAndTheResolvedAreCounted() {
    let state = PullRequestState.shared(for: key, source: gitHub.source)
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }
    let early = Date(timeIntervalSince1970: 100)
    let late = Date(timeIntervalSince1970: 200)
    let threads = [
      thread("T_b", path: "b", line: 1, [comment("b-1", at: early, pending: false)]),
      thread("T_a_file", path: "a", line: nil, [comment("a-file", at: early, pending: false)]),
      thread(
        "T_a2", path: "a", line: 2,
        [
          comment("a2-first", at: early, pending: false, body: "\n   \n一行目\n二行目"),
          comment("a2-reply", at: late),
        ]),
      thread(
        "T_a3_long", path: "a", line: 3,
        [comment("a3-long", at: early, pending: false, body: String(repeating: "あ", count: 300))]),
      thread(
        "T_a1_resolved", path: "a", line: 1, resolved: true,
        [comment("a1", at: early, pending: false)]),
    ]
    gitHub.content = .success(content())
    gitHub.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: "h", pendingReview: .init(id: "R", commentCount: 1),
        threads: threads))
    state.reload()

    let unresolved = state.placements.unresolvedThreads
    XCTAssertEqual(
      unresolved.map(\.thread), ["T_a2", "T_a3_long", "T_a_file", "T_b"],
      "解決済みを除き、パス → 行の順。行を持たないものはそのファイルの最後")
    XCTAssertEqual(unresolved.first?.comment, "a2-first", "最初のコメント")
    XCTAssertEqual(unresolved.first?.firstLine, "一行目", "空白行を飛ばした本文の先頭の 1 行")
    XCTAssertEqual(
      unresolved[1].firstLine.unicodeScalars.count, 200, "長大な 1 行は 200 Unicode スカラーで打ち切る")
    XCTAssertEqual(unresolved.filter { !$0.isPlaceable }.map(\.thread), ["T_a_file"])
    XCTAssertEqual(state.placements.resolvedThreadCount, 1)
  }

  /// コメントを `comments` の順に持つ、パス `path` の行 `line` の新しい側のスレッド（`resolved` なら解決済み）。
  private func thread(
    _ id: String, path: String, line: Int?, resolved: Bool = false,
    _ comments: [GitHubPullRequestReview.Comment]
  ) -> GitHubPullRequestReview.Thread {
    GitHubPullRequestReview.Thread(
      id: id, path: path, lines: line.map { .at(.new, $0) }, isResolved: resolved, canReply: true,
      canResolve: true, canUnresolve: false, comments: comments)
  }

  /// 時刻 `date` に書いた、本文 `body` のコメント（`pending` が偽なら送信済み）。
  private func comment(_ id: String, at date: Date, pending: Bool = true, body: String = "本文")
    -> GitHubPullRequestReview.Comment
  {
    GitHubPullRequestReview.Comment(
      id: id, author: "me", body: body, createdAt: date, isPending: pending)
  }
}
