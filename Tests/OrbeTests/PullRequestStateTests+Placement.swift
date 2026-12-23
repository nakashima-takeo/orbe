import OrbeTestSupport
import XCTest

@testable import Orbe

/// スレッドの置き方から導いた値（`PullRequestState.Placements`）——diff の両端の様子ごとの、未送信のコメントの置けるか・今の
/// diff に置けない未解決のスレッドの数・ファイルごとのコメント数。
///
/// 壊れると何が起きるか: diff を表示できない PR で、未送信のコメントの行を押すと diff の無い場所へ移ろうとする・ファイルの行に
/// 置けないスレッドのコメント数が出る・置けない未解決のスレッドに気づけない。両端を求めている最中に、古い側の行のスレッドは
/// 置けるか分からないのに置けないと数えてしまい、置けない数とコメント数が揺れる。揃える読みをやめた間、未送信のコメントの行が
/// 押せる姿のまま、押しても何も起きない。
extension PullRequestStateTests {
  /// 新しい側の行（N）・古い側の行（O）・行を持たない（F）の、未送信のコメントを持つ未解決のスレッドを、両端の様子ごとに導く。
  /// F はいつも置けない。求め終えた両端では O も置け、求めている最中と、diff が前の両端を見せている間は O の置けるかが分からず
  /// （一覧では置けるとみなし、数には入れない）、diff を表示できないときはどれも置けない。スレッドを読んだ版が違う間は N と O の
  /// 置けるかが分からず（一覧では置けるとみなし、数には入れない。前に決まった答えも無い）、揃える読みをやめていればどれも
  /// 置けない（置けない数に 3 つとも入る）。
  func testPlacementsFollowTheStateOfTheDiffEnds() {
    let threads = [
      thread("N", side: .new, line: 5, comments: 2),
      thread("O", side: .old, line: 5, comments: 1),
      thread("F", side: .new, line: nil, comments: 1),
    ]
    let ends = PullRequestState.DiffEnds(mergeBase: "b", head: "h", renames: [:])
    let cases = [
      Case(
        "求め終えた", .ready(ends, isCurrent: true), placeable: ["N", "O"], unresolved: ["a": 2],
        outdated: 1, counts: ["a": 3]),
      Case(
        "求めている最中", .unknown, placeable: ["N", "O"], unresolved: ["a": 1], outdated: 1,
        counts: ["a": 2]),
      Case("表示できない", .failed, placeable: [], unresolved: [:], outdated: 3, counts: [:]),
      Case(
        "前の両端を見せている", .ready(ends, isCurrent: false), placeable: ["N", "O"],
        unresolved: ["a": 1], outdated: 1, counts: ["a": 2]),
      Case(
        "読んだ版が違う", .ready(ends, isCurrent: true), readAt: "h0", placeable: ["N", "O"],
        unresolved: [:], outdated: 1, counts: [:]),
      Case(
        "揃える読みをやめた", .ready(ends, isCurrent: true), readAt: "h0", readsStopped: true,
        placeable: [], unresolved: [:], outdated: 3, counts: [:]),
    ]
    for item in cases {
      let review = GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: item.readAt,
        pendingReview: .init(id: "R", commentCount: 3), threads: threads)
      let placements = PullRequestState.Placements(
        PullRequestState.PlacementInputs(
          review: review, head: "h", ends: item.ends,
          files: PrChangedFiles([.init(path: "a", change: .modified, isViewed: false)]),
          readsStopped: item.readsStopped
        ), previous: .empty)
      XCTAssertEqual(
        placements.pendingComments.filter(\.isPlaceable).map(\.thread).sorted(), item.placeable,
        "\(item.name): 未送信のコメントの置けるか")
      XCTAssertEqual(
        placements.unresolvedCounts, item.unresolved, "\(item.name): ファイルごとの未解決のスレッドの数")
      XCTAssertEqual(placements.outdatedThreadCount, item.outdated, "\(item.name): 置けない数")
      XCTAssertEqual(placements.commentCounts, item.counts, "\(item.name): ファイルのコメント数")
    }
  }

  /// ファイルごとの未解決スレッド数は、今の diff に置ける未解決スレッドだけをパス別に数え、置けないスレッド・解決済み・
  /// 置ける未解決が 0 件のファイルは含めない。置けない数も未解決だけを数える。
  func testUnresolvedCountsCountOnlyPlaceableUnresolvedThreadsPerFile() {
    let make = { (id: String, path: String, line: Int?, resolved: Bool) in
      GitHubPullRequestReview.Thread(
        id: id, path: path, lines: line.map { .at(.new, $0) }, isResolved: resolved,
        canReply: true, canResolve: !resolved, canUnresolve: resolved,
        comments: [
          .init(
            id: "\(id)-1", author: "me", body: "本文", createdAt: Date(timeIntervalSince1970: 0),
            isPending: false)
        ])
    }
    let review = GitHubPullRequestReview(
      viewerIsAuthor: false, headCommit: "h", pendingReview: nil,
      threads: [
        make("A1", "a.swift", 10, false),
        make("A2", "a.swift", nil, false),
        make("A3", "a.swift", 20, true),
        make("A4", "a.swift", nil, true),
        make("B1", "b.swift", 5, false),
        make("C1", "c.swift", 1, true),
        make("D1", "d.swift", nil, false),
        make("E1", "outside.swift", 3, false),
      ])
    let files = PrChangedFiles(
      ["a.swift", "b.swift", "c.swift", "d.swift"].map {
        .init(path: $0, change: .modified, isViewed: false)
      })
    let ends = PullRequestState.DiffEnds(mergeBase: "b", head: "h", renames: [:])
    let placements = PullRequestState.Placements(
      PullRequestState.PlacementInputs(
        review: review, head: "h", ends: .ready(ends, isCurrent: true), files: files,
        readsStopped: false), previous: .empty)
    XCTAssertEqual(placements.unresolvedCounts, ["a.swift": 1, "b.swift": 1])
    XCTAssertEqual(
      placements.outdatedThreadCount, 3, "行なし 2 件と変更ファイル外 1 件（解決済みの行なし 1 件は数えない）")
  }

  /// 版が揃っているのに変更ファイルに含まれないパスのスレッドは置けない扱いになり、版を揃える読みの途中は未確定のまま
  /// 置けるとみなす。
  func testThreadsOutsideChangedFilesAreUnplaceableWhenHeadsMatch() {
    let outside = GitHubPullRequestReview.Thread(
      id: "T_out", path: "outside.swift", lines: .at(.new, 4), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [
        .init(
          id: "C_out", author: "me", body: "本文", createdAt: Date(timeIntervalSince1970: 0),
          isPending: true)
      ])
    let files = PrChangedFiles([.init(path: "a.swift", change: .modified, isViewed: false)])
    let ends = PullRequestState.DiffEnds(mergeBase: "b", head: "h", renames: [:])

    let matchedReview = GitHubPullRequestReview(
      viewerIsAuthor: false, headCommit: "h", pendingReview: .init(id: "R", commentCount: 1),
      threads: [outside])
    let matched = PullRequestState.Placements(
      PullRequestState.PlacementInputs(
        review: matchedReview, head: "h", ends: .ready(ends, isCurrent: true), files: files,
        readsStopped: false), previous: .empty)
    XCTAssertEqual(matched.pendingComments.map(\.isPlaceable), [false])
    XCTAssertEqual(matched.unresolvedThreads.map(\.isPlaceable), [false])
    XCTAssertEqual(matched.outdatedThreadCount, 1)
    XCTAssertTrue(matched.unresolvedCounts.isEmpty)
    XCTAssertTrue(matched.commentCounts.isEmpty)

    let aligningReview = GitHubPullRequestReview(
      viewerIsAuthor: false, headCommit: "h_new", pendingReview: .init(id: "R", commentCount: 1),
      threads: [outside])
    let aligning = PullRequestState.Placements(
      PullRequestState.PlacementInputs(
        review: aligningReview, head: "h", ends: .ready(ends, isCurrent: true), files: files,
        readsStopped: false), previous: .empty)
    XCTAssertEqual(aligning.pendingComments.map(\.isPlaceable), [true], "版を揃える読みの途中は未確定で置けるとみなす")
    XCTAssertEqual(aligning.unresolvedThreads.map(\.isPlaceable), [true])
    XCTAssertTrue(aligning.unresolvedCounts.isEmpty, "版を揃える読みの途中はファイルごとの未解決数に数えない")
  }

  /// 旧版 diff 表示中に新版 `content` の `changedFiles` からパスが消えた過渡期（push で `readContent` 先行時やベース付け替え時）でも、
  /// 表示中の両端と `changedFiles` の版が一致しない間は新しい側の行のスレッドが `.placeable` のまま維持され、版が揃うと `.unplaceable` になる。
  func testShownPlacementKeepsNewSideThreadsWhileContentIsAheadOrRebased() throws {
    let repo = try TempGitRepo()
    let base1 = repo.head()
    XCTAssertTrue(repo.git(["switch", "-q", "-c", "feat"]).isSuccess)
    try Data("base2\n".utf8).write(to: repo.dir.appendingPathComponent("base.txt"))
    XCTAssertTrue(repo.git(["add", "base.txt"]).isSuccess)
    XCTAssertTrue(repo.git(["commit", "-qm", "base2"]).isSuccess)
    let base2 = repo.head()
    try Data("one\ntwo\n".utf8).write(to: repo.dir.appendingPathComponent("a.txt"))
    XCTAssertTrue(repo.git(["commit", "-qam", "h1"]).isSuccess)
    let head1 = repo.head()
    try Data("one\ntwo\nthree\n".utf8).write(to: repo.dir.appendingPathComponent("a.txt"))
    XCTAssertTrue(repo.git(["commit", "-qam", "h2"]).isSuccess)
    let head2 = repo.head()

    let state = PullRequestState.shared(for: key, source: gitHub.source)
    state.attach(repo: try repo.open(), fetchRemote: nil, headRemote: nil)
    state.beginWatching()
    addTeardownBlock { @MainActor in state.endWatching() }

    let aThread = thread("T_a", side: .new, line: 2, comments: 1)
    let threadOnA = GitHubPullRequestReview.Thread(
      id: aThread.id, path: "a.txt", lines: aThread.lines, isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false, comments: aThread.comments)
    gitHub.content = .success(content(base: base1, head: head1, files: ["a.txt"]))
    gitHub.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: head1, pendingReview: nil, threads: [threadOnA]))
    state.reload()
    pumpMain(until: { state.diffEnds?.head == head1 }, "前提: 旧版 H1 の両端が揃う")
    let ends1 = try XCTUnwrap(state.diffEnds)
    XCTAssertEqual(state.placement(of: threadOnA, shown: ends1), .placeable)

    // push 後の読み直しで content（H2。a.txt が変更ファイルから消えた）だけが先に返り、review はまだ H1 の過渡期。
    gitHub.answersAtOnce = false
    gitHub.answersReviewAtOnce = false
    gitHub.content = .success(content(base: base1, head: head2, files: ["other.txt"]))
    state.reload()
    pumpMain(until: { !self.gitHub.contentRequests.isEmpty }, "前提: 新版 content の読みが始まる")
    gitHub.answerContent()
    pumpMain(until: { state.diffEnds?.head == head2 }, "前提: diffEnds が新版 H2 へ進む")
    XCTAssertEqual(
      state.placement(of: threadOnA, shown: ends1), .placeable,
      "旧版 diff 表示中は新版 changedFiles からパスが消えても表示中スレッドを .placeable のまま維持する")

    // ベース付け替えで head は同じ head1 だが mergeBase が base1 → base2 へ変わり diffEnds != ends1 になった過渡期。
    gitHub.answersAtOnce = true
    gitHub.answersReviewAtOnce = true
    gitHub.content = .success(content(base: base2, head: head1, files: ["other.txt"]))
    gitHub.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: head1, pendingReview: nil, threads: [threadOnA]))
    state.reload()
    pumpMain(
      until: { state.diffEnds?.mergeBase == base2 && state.diffEnds?.head == head1 },
      "前提: ベース付け替え後の両端が揃う")
    XCTAssertEqual(
      state.placement(of: threadOnA, shown: ends1), .placeable,
      "ベース付け替え時の旧版 diff（diffEnds != ends）でも .placeable を維持する")
    let currentEnds = try XCTUnwrap(state.diffEnds)
    XCTAssertNotEqual(currentEnds, ends1)
    XCTAssertEqual(
      state.placement(of: threadOnA, shown: currentEnds), .unplaceable,
      "表示中の両端と changedFiles の版が一致した時点で変更ファイル外パスは .unplaceable になる")
  }

  /// 両端の様子 1 つと、そのときに導く値。
  private struct Case {
    let name: String
    let ends: PullRequestState.PlacementEnds
    let readAt: String
    let readsStopped: Bool
    let placeable: [String]
    let unresolved: [String: Int]
    let outdated: Int
    let counts: [String: Int]

    init(
      _ name: String, _ ends: PullRequestState.PlacementEnds, readAt: String = "h",
      readsStopped: Bool = false, placeable: [String], unresolved: [String: Int], outdated: Int,
      counts: [String: Int]
    ) {
      self.name = name
      self.ends = ends
      self.readAt = readAt
      self.readsStopped = readsStopped
      self.placeable = placeable
      self.unresolved = unresolved
      self.outdated = outdated
      self.counts = counts
    }
  }

  /// パス a の側 `side` の行 `line` の、`comments` 件のコメント（最後の 1 件が未送信）を持つ未解決のスレッド。
  private func thread(_ id: String, side: GitHubDiffSide, line: Int?, comments: Int)
    -> GitHubPullRequestReview.Thread
  {
    GitHubPullRequestReview.Thread(
      id: id, path: "a", lines: line.map { .at(side, $0) }, isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: (1...comments).map {
        .init(
          id: "\(id)-\($0)", author: "me", body: "本文", createdAt: Date(timeIntervalSince1970: 0),
          isPending: $0 == comments)
      })
  }
}
