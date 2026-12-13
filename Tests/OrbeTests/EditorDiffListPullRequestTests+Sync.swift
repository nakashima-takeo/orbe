import AppKit
import OrbeEditorCore
import OrbeTestSupport
import XCTest

@testable import Orbe

/// PR 概要の一覧の他画面復帰同期・一覧外パスへの保留 reveal と版揃え待機・キャッシュ済み PR 切替時の左列選択同期。
///
/// 壊れると何が起きるか。他画面にいる間に並び順や変更ファイルが変わったあと PR 画面へ戻ると古い一覧のまま残る。
/// 版揃え中に一覧外パスのスレッドを押すと個別 diff へ飛ぶ・保留されず到達しない・揃える読みをやめても保留が残る。
/// 一覧内区画で旧版の `.unavailable(.nowhere)` 解決が起きると版揃え中なのに頼みが破棄される。
/// キャッシュ済み別 PR へ切り替わった自動表示で左列が未選択のままになる。
extension EditorDiffListPullRequestTests {
  /// 他画面へ移っている間にツリー・リスト表示が変わってから PR 画面へ戻ると、保持中の概要一覧の並び順が同期される。
  func testReturningFromAnotherScreenSyncsHeldOverviewListOrder() throws {
    let pane = scene.pane
    let editor = scene.group.editor
    let state = try XCTUnwrap(scene.panel.state)
    let treeOrder = state.changedFiles.order(asTree: true).files.map(\.path)
    let listOrder = state.changedFiles.order(asTree: false).files.map(\.path)
    XCTAssertNotEqual(treeOrder, listOrder, "前提: ツリーとリストで並びが違う")
    XCTAssertEqual(list.files.map(\.path), treeOrder, "前提: ツリー順で開いている")

    editor.selectScreen(.files)
    XCTAssertNil(pane.diffList, "前提: 他画面にいる間は本体に概要一覧が出ていない")
    pane.sidebar.setPullRequestFilesAsTree(false)
    nextTurn()

    editor.selectScreen(.pullRequest)
    XCTAssertIdentical(pane.diffList, list, "保持していた概要一覧へ戻る")
    XCTAssertEqual(list.files.map(\.path), listOrder, "他画面からの復帰時に並び順が同期される")
  }

  /// 他画面にいる間に変更ファイル一覧の内容が変わってから PR 画面へ戻ると、保持中の概要一覧のファイル列が同期される。
  func testReturningFromAnotherScreenSyncsHeldOverviewListChangedFiles() throws {
    let env = try makeTwoPullRequestHost()
    defer { env.cleanup() }
    let pane = env.pane
    let editor = env.tab.group.editor
    editor.selectScreen(.pullRequest)
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { pane.pullRequest.state?.content?.number == 1 && pane.diffList != nil },
      "前提: PR #1 の概要一覧が出る")
    let held = try XCTUnwrap(pane.diffList)
    XCTAssertEqual(held.files.map(\.path), ["first.swift"], "前提: 初期の変更ファイルは 1 件")

    let state = try XCTUnwrap(pane.pullRequest.state)
    // 別の面が同じ PR 状態を見続けている間に変更ファイルが増えた想定（復帰時に再読込が走らない条件）。
    state.beginWatching()
    defer { state.endWatching() }
    editor.selectScreen(.files)
    XCTAssertNil(pane.diffList, "前提: 他画面にいる間は概要一覧が出ていない")
    env.gitHub1.content = .success(env.makeContent(1, ["first.swift", "added.swift"]))
    state.reload()
    pumpMain(
      until: { state.changedFiles.list.files.count == 2 },
      "前提: 他画面にいる間に変更ファイルが 2 件へ更新される")

    editor.selectScreen(.pullRequest)
    XCTAssertIdentical(pane.diffList, held, "保持していた概要一覧へ戻る")
    XCTAssertEqual(
      held.files.map(\.path), ["added.swift", "first.swift"],
      "他画面からの復帰時に変更ファイル一覧が同期される")
  }

  /// `alignHeads` 中に一覧外パスのスレッドへ reveal すると個別 diff へ飛ばず概要の一覧のまま保留され、版揃え完了後の
  /// `setFiles` で対象スレッドへ到達・強調される。
  func testRevealDefersMissingPathInOverviewListUntilAlignmentCompletes() throws {
    let env = try makeTwoPullRequestHost()
    defer { env.cleanup() }
    let pane = env.pane
    env.tab.group.editor.selectScreen(.pullRequest)
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { pane.pullRequest.state?.content?.number == 1 && pane.diffList != nil },
      "前提: PR #1 の概要一覧が出る")
    let held = try XCTUnwrap(pane.diffList)
    let state = try XCTUnwrap(pane.pullRequest.state)
    pumpMain(until: { state.diffEnds?.head == env.head }, "前提: 旧版 H1 の両端が揃う")

    try Data("let added = 1\n".utf8).write(to: env.repo.dir.appendingPathComponent("added.swift"))
    XCTAssertTrue(env.repo.git(["add", "added.swift"]).isSuccess)
    XCTAssertTrue(env.repo.git(["commit", "-qm", "add added.swift"]).isSuccess)
    let head2 = env.repo.head()
    let addedThread = GitHubPullRequestReview.Thread(
      id: "T_added", path: "added.swift", lines: .at(.new, 1), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [
        .init(
          id: "C_added", author: "sora", body: "追加ファイルへのコメント",
          createdAt: Date(timeIntervalSince1970: 0), isPending: false)
      ])
    env.gitHub1.answersAtOnce = false
    env.gitHub1.answersReviewAtOnce = false
    env.gitHub1.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: head2, pendingReview: nil, threads: [addedThread]))
    state.reload()
    pumpMain(
      until: { !env.gitHub1.contentRequests.isEmpty && !env.gitHub1.reviewRequests.isEmpty },
      "前提: content と review の読みが飛ぶ")
    env.gitHub1.answerReview()
    env.gitHub1.answerContent()
    pumpMain(
      until: {
        state.review?.headCommit == head2 && state.content?.headCommit == env.head
          && !state.stoppedAligning && !env.gitHub1.contentRequests.isEmpty
          && !env.gitHub1.reviewRequests.isEmpty
      }, "前提: alignHeads 進行中で content は H1・review は H2")

    let unresolved = try XCTUnwrap(
      state.placements.unresolvedThreads.first { $0.thread == "T_added" },
      "前提: 版揃え中は未確定で置けるとみなされる")
    XCTAssertTrue(unresolved.isPlaceable)
    pane.pullRequest.showThread(unresolved)
    XCTAssertNil(pane.diff, "版揃え中でも個別 diff へフォールバックしない")
    XCTAssertIdentical(pane.diffList, held, "概要の一覧のまま留まる")
    XCTAssertEqual(held.pendingReveal?.key.path, "added.swift", "一覧外パスの reveal を保留する")

    env.gitHub1.content = .success(
      env.makeContentAt(1, ["first.swift", "added.swift"], head2, .open))
    env.gitHub1.answerReview()
    env.gitHub1.answerContent()
    pumpMain(
      until: {
        guard let addedKey = held.files.first(where: { $0.path == "added.swift" }) else {
          return false
        }
        return held.pendingReveal == nil
          && held.diff(of: addedKey)?.comments?.zone(thread: "T_added")?.isHighlighted == true
      }, "版揃え完了後の setFiles で対象スレッドへ到達し強調される")
  }

  /// 版一致で変更ファイル外と確定している場合や、揃える読みをやめた（`stoppedAligning`）場合は保留 reveal が破棄される。
  func testPendingRevealIsPrunedWhenAlignmentStopsOrPathIsAbsentAtMatchedHead() throws {
    let env = try makeTwoPullRequestHost()
    defer { env.cleanup() }
    let pane = env.pane
    env.tab.group.editor.selectScreen(.pullRequest)
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { pane.pullRequest.state?.content?.number == 1 && pane.diffList != nil },
      "前提: PR #1 の概要一覧が出る")
    let held = try XCTUnwrap(pane.diffList)
    let state = try XCTUnwrap(pane.pullRequest.state)
    pumpMain(until: { state.diffEnds?.head == env.head }, "前提: 旧版 H1 の両端が揃う")

    let absentThread = PullRequestState.UnresolvedThread(
      thread: "T_absent", comment: "C_absent", path: "never.swift", lines: .at(.new, 1),
      author: "sora", firstLine: "一覧に無いファイル", createdAt: Date(timeIntervalSince1970: 0),
      isPlaceable: true)
    pane.pullRequest.showThread(absentThread)
    XCTAssertNil(pane.diff, "個別 diff へフォールバックしない")
    XCTAssertIdentical(pane.diffList, held, "概要の一覧に留まる")
    XCTAssertNil(held.pendingReveal, "版一致で変更ファイル外と確定しているため保留は即破棄される")

    let head3 = String(repeating: "3", count: 40)
    let ghostThread = GitHubPullRequestReview.Thread(
      id: "T_ghost", path: "ghost.swift", lines: .at(.new, 1), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [
        .init(
          id: "C_ghost", author: "sora", body: "到達しないスレッド",
          createdAt: Date(timeIntervalSince1970: 0), isPending: false)
      ])
    env.gitHub1.answersAtOnce = false
    env.gitHub1.answersReviewAtOnce = false
    env.gitHub1.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: head3, pendingReview: nil, threads: [ghostThread]))
    state.reload()
    pumpMain(
      until: { !env.gitHub1.contentRequests.isEmpty && !env.gitHub1.reviewRequests.isEmpty },
      "前提: 再読込が始まる")
    env.gitHub1.answerReview()
    env.gitHub1.answerContent()
    pumpMain(
      until: {
        state.review?.headCommit == head3 && !state.stoppedAligning
          && !env.gitHub1.contentRequests.isEmpty && !env.gitHub1.reviewRequests.isEmpty
      }, "前提: head1 vs head3 で alignHeads が走る")
    let ghost = try XCTUnwrap(state.placements.unresolvedThreads.first { $0.thread == "T_ghost" })
    pane.pullRequest.showThread(ghost)
    XCTAssertEqual(held.pendingReveal?.key.path, "ghost.swift", "前提: alignHeads 中は保留される")

    env.gitHub1.answerReview()
    env.gitHub1.answerContent()
    pumpMain(until: { state.stoppedAligning }, "前提: 揃える読みをやめた状態になる")
    XCTAssertNil(held.pendingReveal, "揃える読みをやめたら保留 reveal が破棄される")
  }

  /// 一覧内区画で旧版両端による `.unavailable(.nowhere)` 解決が返っても、版揃え進行中は `revealRequest` を破棄せず、
  /// 版が揃った後にスレッドへ到達・強調する。
  func testUnavailableNowhereDuringHeadAlignmentKeepsRevealRequestUntilHeadsMatch() throws {
    let env = try makeTwoPullRequestHost()
    defer { env.cleanup() }
    let pane = env.pane
    // 旧版 H1 のコミットには存在しない later.swift を一覧に含めた状態で開く。
    try Data("let later = 1\n".utf8).write(to: env.repo.dir.appendingPathComponent("later.swift"))
    XCTAssertTrue(env.repo.git(["add", "later.swift"]).isSuccess)
    XCTAssertTrue(env.repo.git(["commit", "-qm", "add later.swift"]).isSuccess)
    let head2 = env.repo.head()

    let laterThread = GitHubPullRequestReview.Thread(
      id: "T_later", path: "later.swift", lines: .at(.new, 1), isResolved: false, canReply: true,
      canResolve: true, canUnresolve: false,
      comments: [
        .init(
          id: "C_later", author: "sora", body: "新版ファイルのコメント",
          createdAt: Date(timeIntervalSince1970: 0), isPending: false)
      ])
    env.gitHub1.answersAtOnce = false
    env.gitHub1.answersReviewAtOnce = false
    env.gitHub1.content = .success(
      env.makeContentAt(1, ["first.swift", "later.swift"], env.head, .open))
    env.gitHub1.review = .success(
      GitHubPullRequestReview(
        viewerIsAuthor: false, headCommit: head2, pendingReview: nil, threads: [laterThread]))
    env.tab.group.editor.selectScreen(.pullRequest)
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { !env.gitHub1.contentRequests.isEmpty && !env.gitHub1.reviewRequests.isEmpty },
      "前提: 初回読みが飛ぶ")
    env.gitHub1.answerContent()
    env.gitHub1.answerReview()
    pumpMain(
      until: {
        pane.diffList != nil && pane.pullRequest.state?.diffEnds?.head == env.head
          && pane.pullRequest.state?.stoppedAligning == false
          && !env.gitHub1.contentRequests.isEmpty && !env.gitHub1.reviewRequests.isEmpty
      }, "前提: 旧版 H1 の両端と一覧が立ち上がり、alignHeads が走っている")

    let held = try XCTUnwrap(pane.diffList)
    let laterKey = try XCTUnwrap(held.files.first { $0.path == "later.swift" })
    held.reveal(
      .thread("T_later", comment: "C_later", highlight: true), in: laterKey, motion: .editorSmooth)
    pumpMain(
      until: {
        if case .unavailable(.nowhere)? = held.diff(of: laterKey)?.content { true } else { false }
      }, "前提: 旧版 H1 では later.swift が .unavailable(.nowhere) として解決される")
    XCTAssertEqual(
      held.diff(of: laterKey)?.comments?.revealRequest?.thread, "T_later",
      "版揃え進行中は旧版 .unavailable(.nowhere) で revealRequest を破棄しない")

    env.gitHub1.content = .success(
      env.makeContentAt(1, ["first.swift", "later.swift"], head2, .open))
    env.gitHub1.answerContent()
    env.gitHub1.answerReview()
    pumpMain(
      until: {
        held.diff(of: laterKey)?.content == .ready
          && held.diff(of: laterKey)?.comments?.zone(thread: "T_later")?.isHighlighted == true
      }, "版が揃った後に later.swift のスレッドへ到達し強調される")
  }

  /// 同一ブランチ上で個別 diff 表示中にキャッシュ済みの別 PR へ切り替わった自動表示でも、左列で「概要」の行が選ばれる。
  func testSwitchingToCachedPullRequestSelectsOverviewRowAutomatically() throws {
    let env = try makeTwoPullRequestHost()
    defer { env.cleanup() }
    let pane = env.pane
    env.tab.group.editor.selectScreen(.pullRequest)
    pane.layoutSubtreeIfNeeded()
    pumpMain(
      until: { pane.pullRequest.state?.content?.number == 1 && pane.diffList != nil },
      "前提: PR #1 の概要一覧が出る")

    pane.pullRequest.click(.file("first.swift"))
    pumpMain(until: { pane.diff?.id.path == "first.swift" }, "前提: PR #1 の個別 diff を開いている")

    env.switchActive(2)
    pane.pullRequest.pullRequest.reload()
    pumpMain(
      until: {
        if case .pullRequestOverview(let state)? = pane.shownDiffList {
          return state === env.pr2
        }
        return false
      }, "キャッシュ済み PR #2 の概要一覧へ自動で切り替わる")
    XCTAssertEqual(pane.pullRequest.selection, .overview, "自動表示された PR #2 でも左列が概要を選ぶ")
  }
}
